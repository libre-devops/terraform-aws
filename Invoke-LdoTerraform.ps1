<#
.SYNOPSIS
    Runs the Terraform lifecycle (init, validate, lint, scan, plan, apply, destroy) against
    AWS for one or more stacks, using the LibreDevOpsHelpers module.

.DESCRIPTION
    The engine behind the libre-devops/terraform-aws GitHub Action. It signs in to nothing: the
    action assumes an IAM role with GitHub OIDC before this script starts, and a run by hand uses
    the credentials already in the environment (aws login or aws sso login first). String-typed
    boolean parameters are used so the composite action can pass them straight through. Boolean
    and JSON-array inputs are parsed once at the top, mutually exclusive combinations are
    rejected, and each stack is processed in turn (in reverse numeric order for destroys).
    Configuration is gated with tflint and trivy. All logging goes through Write-LdoLog on the
    OpenTelemetry format, with a trace started for the run and a fresh span per stack.
#>
param (
    [string]$TerraformCodeLocation = "examples",
    [string]$TerraformStackToRunJson = '["complete"]',

    [string]$RunTerraformInit = "true",
    [string]$RunTerraformValidate = "true",
    [string]$RunTerraformPlan = "true",
    [string]$RunTerraformPlanDestroy = "false",
    [string]$RunTerraformApply = "false",
    [string]$RunTerraformDestroy = "false",

    # No -upgrade by default, so a stack's dependency lock file decides the provider versions.
    [string]$TerraformInitExtraArgsJson = '["-reconfigure"]',
    [string]$TerraformInitCreateBackendStateFileName = "true",
    [string]$TerraformInitCreateBackendStateFilePrefix = "",
    [string]$TerraformInitCreateBackendStateFileSuffix = "",
    [string]$TerraformPlanExtraArgsJson = '[]',
    [string]$TerraformPlanDestroyExtraArgsJson = '[]',
    [string]$TerraformApplyExtraArgsJson = '[]',
    [string]$TerraformDestroyExtraArgsJson = '[]',

    # ---------- S3 backend: the state bucket and its region, added to the init args when set ----------
    # Each becomes a -backend-config argument, unless the init args already carry that key.
    [string]$BackendBucket = "",
    [string]$BackendRegion = "",

    [string]$TerraformPlanFileName = "tfplan.plan",
    [string]$TerraformDestroyPlanFileName = "tfplan-destroy.plan",

    [string]$InstallTenvTerraform = "true",
    [string]$TerraformVersion = "latest",

    [string]$CreateTerraformWorkspace = "true",
    [string]$TerraformWorkspace = "dev",

    [string]$RunTfLint = "true",
    [string]$InstallTfLint = "false",
    [string]$TfLintConfigFile = "",
    [string]$TfLintSoftFail = "false",
    [string]$TfLintExtraArgsJson = '[]',

    [string]$RunTrivy = "true",
    [string]$InstallTrivy = "false",
    [string]$TrivySkipChecks = "",
    [string]$TrivySoftFail = "false",
    [string]$TrivyExtraArgsJson = '[]',

    # ---------- Conftest / OPA policy checks (against the plan JSON) ----------
    # Off by default, with no policy repository: the Libre DevOps Rego library holds Azure naming
    # rules today, so name your own policies with ConftestPoliciesPath or ConftestPoliciesRepo.
    [string]$RunConftest = "false",
    [string]$InstallConftest = "false",
    [string]$ConftestPoliciesPath = "",
    [string]$ConftestPoliciesRepo = "",
    [string]$ConftestPoliciesRef = "main",
    [string]$ConftestFailOnWarn = "false",

    # ---------- Terraform policy: the policies in the repository and their tests, not the plan ----------
    [string]$RunTfPolicy = "false",
    [string]$InstallTfPolicy = "false",
    [string]$TfPolicyVersion = "0.5.0",
    [string]$TfPolicyPoliciesPath = "policies",
    [string]$TfPolicyTestsPath = "tests",
    [string]$TfPolicyExcludeRulesJson = "[]",
    [string]$TfPolicySoftFail = "false",

    # ---------- AWS region ----------
    # When set, exported as AWS_REGION and AWS_DEFAULT_REGION for Terraform and the s3 backend.
    # Empty leaves whatever region the environment already has.
    [string]$AwsRegion = "",

    [string]$DeletePlanFiles = "true",
    [string]$EnablePrettyPrintOfFindings = "true",
    [string]$ExportGitContext = "true",
    [string]$DebugMode = "false",
    [string]$LogLevel = "INFO",
    [string]$LogFormat = "Json"
)

$ErrorActionPreference = 'Stop'
$currentWorkingDirectory = (Get-Location).Path
$fullTerraformCodePath = Join-Path -Path $currentWorkingDirectory -ChildPath $TerraformCodeLocation

. (Join-Path $PSScriptRoot 'Import-LdoHelpers.ps1')

# --- Logger configuration and a trace for the whole run -----------------------------------
if (-not $env:LDO_SERVICE_NAME) { $env:LDO_SERVICE_NAME = 'terraform-aws' }
Set-LdoLogLevel -Level ($LogLevel.ToUpperInvariant())
Set-LdoLogFormat -Format $LogFormat
Set-LdoTraceContext -Generate

# Start with a clean findings store so the end-of-run summary reflects only this run.
Clear-LdoFinding

$invocation = $MyInvocation.MyCommand.Name
Write-LdoLog -Level INFO -Message "LibreDevOpsHelpers loaded; starting terraform-aws run." -InvocationName $invocation

$convertedDebugMode = ConvertTo-LdoBoolean $DebugMode
if ($convertedDebugMode) {
    $Global:DebugPreference = 'Continue'
    $env:TF_LOG = 'DEBUG'
    Set-LdoLogLevel -Level 'DEBUG'
}
else {
    $Global:DebugPreference = 'SilentlyContinue'
}

$processedStacks = @()

# A shallow clone of the Conftest policies, if this run makes one; removed in the finally block.
$conftestTempClone = $null

try {
    # --- Parse JSON array inputs ----------------------------------------------------------
    $TerraformStackToRun = $TerraformStackToRunJson | ConvertFrom-Json
    if (-not ($TerraformStackToRun -is [System.Collections.IEnumerable])) {
        throw "TerraformStackToRunJson did not parse to an array."
    }
    $TerraformInitExtraArgs = @($TerraformInitExtraArgsJson | ConvertFrom-Json)
    $TerraformPlanExtraArgs = @($TerraformPlanExtraArgsJson | ConvertFrom-Json)
    $TerraformPlanDestroyExtraArgs = @($TerraformPlanDestroyExtraArgsJson | ConvertFrom-Json)
    $TerraformApplyExtraArgs = @($TerraformApplyExtraArgsJson | ConvertFrom-Json)
    $TerraformDestroyExtraArgs = @($TerraformDestroyExtraArgsJson | ConvertFrom-Json)
    $TfLintExtraArgs = @($TfLintExtraArgsJson | ConvertFrom-Json)
    $TrivyExtraArgs = @($TrivyExtraArgsJson | ConvertFrom-Json)
    $TfPolicyExcludeRules = @($TfPolicyExcludeRulesJson | ConvertFrom-Json)

    # --- S3 backend: add the state bucket and its region to the init args -----------------
    # A key the caller already gave in the init args is left alone, as the state key is.
    foreach ($setting in @(@{ Key = 'bucket'; Value = $BackendBucket }, @{ Key = 'region'; Value = $BackendRegion })) {
        if ([string]::IsNullOrWhiteSpace($setting.Value)) { continue }
        if ($TerraformInitExtraArgs | Where-Object { $_ -like "-backend-config=$($setting.Key)=*" }) {
            Write-LdoLog -Level WARN -Message "The init args already set the backend $($setting.Key); the backend-$($setting.Key) input is not used." -InvocationName $invocation
            continue
        }
        $TerraformInitExtraArgs += "-backend-config=$($setting.Key)=$($setting.Value)"
    }

    # --- AWS region for Terraform, the provider and the s3 backend ------------------------
    if (-not [string]::IsNullOrWhiteSpace($AwsRegion)) {
        $env:AWS_REGION = $AwsRegion
        $env:AWS_DEFAULT_REGION = $AwsRegion
        Write-LdoLog -Level INFO -Message "AWS region for this run: $AwsRegion" -InvocationName $invocation
    }

    # --- Convert string flags to booleans -------------------------------------------------
    $doInit = ConvertTo-LdoBoolean $RunTerraformInit
    $doValidate = ConvertTo-LdoBoolean $RunTerraformValidate
    $doPlan = ConvertTo-LdoBoolean $RunTerraformPlan
    $doPlanDestroy = ConvertTo-LdoBoolean $RunTerraformPlanDestroy
    $doApply = ConvertTo-LdoBoolean $RunTerraformApply
    $doDestroy = ConvertTo-LdoBoolean $RunTerraformDestroy

    # A destroy run tears infrastructure down, so the lint/scan/policy gates are skipped: a
    # security finding on something being destroyed is not a reason to block the teardown.
    $isDestroyRun = $doPlanDestroy -or $doDestroy

    $createBackendKey = ConvertTo-LdoBoolean $TerraformInitCreateBackendStateFileName
    $backendKeyPrefix = ConvertTo-LdoNull $TerraformInitCreateBackendStateFilePrefix
    $backendKeySuffix = ConvertTo-LdoNull $TerraformInitCreateBackendStateFileSuffix

    $installTenv = ConvertTo-LdoBoolean $InstallTenvTerraform
    $createWorkspace = ConvertTo-LdoBoolean $CreateTerraformWorkspace

    $doTfLint = ConvertTo-LdoBoolean $RunTfLint
    $doInstallTfLint = ConvertTo-LdoBoolean $InstallTfLint
    $doTfLintSoftFail = ConvertTo-LdoBoolean $TfLintSoftFail

    $doTrivy = ConvertTo-LdoBoolean $RunTrivy
    $doInstallTrivy = ConvertTo-LdoBoolean $InstallTrivy
    $doTrivySoftFail = ConvertTo-LdoBoolean $TrivySoftFail

    $doConftest = ConvertTo-LdoBoolean $RunConftest
    $doInstallConftest = ConvertTo-LdoBoolean $InstallConftest
    $doConftestFailOnWarn = ConvertTo-LdoBoolean $ConftestFailOnWarn

    # Nor are the policies in the repository checked while something is torn down.
    $doTfPolicy = (ConvertTo-LdoBoolean $RunTfPolicy) -and -not $isDestroyRun
    $doInstallTfPolicy = ConvertTo-LdoBoolean $InstallTfPolicy
    $doTfPolicySoftFail = ConvertTo-LdoBoolean $TfPolicySoftFail

    $doDeletePlanFiles = ConvertTo-LdoBoolean $DeletePlanFiles
    $prettyPrintFindings = ConvertTo-LdoBoolean $EnablePrettyPrintOfFindings
    $doExportGitContext = ConvertTo-LdoBoolean $ExportGitContext

    # --- Mutual exclusivity and ordering guards -------------------------------------------
    if (-not $doInit -and ($doPlan -or $doPlanDestroy -or $doApply -or $doDestroy)) {
        throw "Terraform init must run before plan, apply, or destroy operations."
    }
    if ($doPlan -and $doPlanDestroy) {
        throw "run-terraform-plan and run-terraform-plan-destroy cannot both be true."
    }
    if ($doApply -and $doDestroy) {
        throw "run-terraform-apply and run-terraform-destroy cannot both be true."
    }
    if ($doApply -and -not $doPlan) {
        throw "run-terraform-apply requires run-terraform-plan to be true."
    }
    if ($doDestroy -and -not $doPlanDestroy) {
        throw "run-terraform-destroy requires run-terraform-plan-destroy to be true."
    }

    # --- Export the git context as TF_VAR_* for the tags module --------------------------
    # Sets TF_VAR_deployed_branch / TF_VAR_deployed_repo from the checkout so a stack root variable
    # of the same name (forwarded into the tags module) produces DeployedBranch / DeployedRepo tags.
    if ($doExportGitContext) {
        try {
            Export-LdoGitContextToTfVar
        }
        catch {
            Write-LdoLog -Level WARN -Message "Could not export git context: $($_.Exception.Message)" -InvocationName $invocation
        }
    }

    # --- Tooling install ------------------------------------------------------------------
    if ($installTenv) {
        Install-LdoTenv
        Test-LdoTenv
        if ($TerraformVersion -match '^\d+\.\d+\.\d+(-[0-9A-Za-z.]+)?$') {
            # A full version goes straight to tenv. The helper takes latest, latest-1 or a version
            # prefix such as 1.17, and finds no match for a full version such as 1.17.3.
            Write-LdoLog -Level INFO -Message "Installing Terraform $TerraformVersion with tenv." -InvocationName $invocation
            & tenv tf install $TerraformVersion
            if ($LASTEXITCODE -ne 0) { throw "tenv could not install Terraform $TerraformVersion." }
            & tenv tf use $TerraformVersion
            if ($LASTEXITCODE -ne 0) { throw "tenv could not select Terraform $TerraformVersion." }
        }
        else {
            Invoke-LdoTenvTerraformInstall -TerraformVersion $TerraformVersion
        }
    }
    Assert-LdoCommand -Name @('terraform')

    if ($doInstallTfLint -and $doTfLint) { Install-LdoTfLint }
    if ($doInstallTrivy -and $doTrivy) { Install-LdoTrivy }
    if ($doInstallConftest -and $doConftest) { Install-LdoConftest }
    if ($doInstallTfPolicy -and $doTfPolicy) { Install-LdoTfPolicy -Version $TfPolicyVersion }

    # --- Check the repository's own Terraform policies (.policy.hcl) and their tests ----------
    # Needs no plan, so it runs once, before the first one. Judging a real plan takes HCP Terraform,
    # with the folder attached to it as a policy set.
    if ($doTfPolicy) {
        Invoke-LdoTfPolicyCheck -PolicyPath $TfPolicyPoliciesPath -TestPath $TfPolicyTestsPath -ExcludeRule $TfPolicyExcludeRules -SoftFail:$doTfPolicySoftFail
    }

    # --- Resolve the Conftest policy directory once (a local path, else a shallow clone) ------
    # The policies are checked against the plan JSON after planning. A caller-supplied path wins;
    # otherwise the named policies repository is cloned at the given ref.
    $conftestPolicyDir = $null
    if ($doConftest) {
        if ($ConftestPoliciesPath -and (Test-Path $ConftestPoliciesPath)) {
            $conftestPolicyDir = (Resolve-Path $ConftestPoliciesPath).Path
            Write-LdoLog -Level INFO -Message "Using Conftest policies at $conftestPolicyDir" -InvocationName $invocation
        }
        elseif ($ConftestPoliciesRepo) {
            $conftestTempClone = Join-Path ([System.IO.Path]::GetTempPath()) ("ldo-conftest-policies-" + [guid]::NewGuid())
            $repoUrl = if ($ConftestPoliciesRepo -match '^https?://|\.git$') { $ConftestPoliciesRepo } else { "https://github.com/$ConftestPoliciesRepo.git" }
            Write-LdoLog -Level INFO -Message "Cloning Conftest policies $ConftestPoliciesRepo@$ConftestPoliciesRef" -InvocationName $invocation
            & git clone --depth 1 --branch $ConftestPoliciesRef $repoUrl $conftestTempClone
            Assert-LdoLastExitCode -Operation "clone conftest policies $ConftestPoliciesRepo@$ConftestPoliciesRef"
            $conftestPolicyDir = Join-Path $conftestTempClone 'policies'
        }

        if (-not ($conftestPolicyDir -and (Test-Path $conftestPolicyDir))) {
            Write-LdoLog -Level WARN -Message "run-conftest is true but no policy directory could be resolved (set conftest-policies-path or conftest-policies-repo); skipping Conftest." -InvocationName $invocation
            $doConftest = $false
        }
    }

    # --- Resolve stacks, reversing order for destroys -------------------------------------
    $stackFolders = Get-LdoTerraformStackFolders -CodeRoot $fullTerraformCodePath -StacksToRun $TerraformStackToRun

    if ($doPlanDestroy -or $doDestroy) {
        $numericFolders = $stackFolders |
            Where-Object { ($_ -split '[\\/]+')[-1] -match '^\d+[-_]' } |
            Sort-Object { [int](($_ -split '[\\/]+')[-1] -replace '^(\d+)[-_].*', '$1') } -Descending
        $otherFolders = $stackFolders | Where-Object { $_ -notin $numericFolders }
        $stackFolders = @($numericFolders) + @($otherFolders)
        Write-LdoLog -Level INFO -Message "Destroy run: processing stacks in reverse order: $($stackFolders -join ', ')" -InvocationName $invocation
    }

    foreach ($folder in $stackFolders) {
        # A fresh span per stack keeps the run as one trace with a span per unit of work.
        Set-LdoTraceContext -SpanId (New-LdoSpanId)
        $processedStacks += $folder
        Write-LdoLog -Level INFO -Message "Processing stack: $folder" -InvocationName $invocation -Data @{ stack = $folder }

        Invoke-LdoTerraformFmtCheck -CodePath $folder

        if ($doInit) {
            if ($createBackendKey) {
                Invoke-LdoTerraformInit -CodePath $folder -InitArgs $TerraformInitExtraArgs -CreateBackendKey -StackFolderName $folder -BackendKeyPrefix $backendKeyPrefix -BackendKeySuffix $backendKeySuffix
            }
            else {
                Invoke-LdoTerraformInit -CodePath $folder -InitArgs $TerraformInitExtraArgs
            }
        }

        if ($doInit -and $createWorkspace -and -not [string]::IsNullOrWhiteSpace($TerraformWorkspace)) {
            Invoke-LdoTerraformWorkspaceSelect -CodePath $folder -WorkspaceName $TerraformWorkspace
        }

        if ($doInit -and $doValidate) {
            Invoke-LdoTerraformValidate -CodePath $folder
        }

        # Lint and scan before planning, and fail closed unless soft-fail is set (skipped on a
        # destroy run). Switches and array arguments are only added to the splat when set: splatting
        # an empty array binds the parameter to $null, which then trips ".Count" under Set-StrictMode
        # inside the helper.
        if ($doTfLint -and -not $isDestroyRun) {
            $tfLintParams = @{ CodePath = $folder }
            if ($TfLintConfigFile) { $tfLintParams.ConfigFile = $TfLintConfigFile }
            if ($doTfLintSoftFail) { $tfLintParams.SoftFail = $true }
            if ($TfLintExtraArgs.Count -gt 0) { $tfLintParams.ExtraArgs = $TfLintExtraArgs }
            Invoke-LdoTfLint @tfLintParams
        }
        if ($doTrivy -and -not $isDestroyRun) {
            $trivySkip = if ([string]::IsNullOrWhiteSpace($TrivySkipChecks)) { @() } else { $TrivySkipChecks -split ',' | ForEach-Object { $_.Trim() } }
            $trivyParams = @{ CodePath = $folder }
            if ($doTrivySoftFail) { $trivyParams.SoftFail = $true }
            if ($trivySkip.Count -gt 0) { $trivyParams.TrivySkipChecks = $trivySkip }
            if ($TrivyExtraArgs.Count -gt 0) { $trivyParams.ExtraArgs = $TrivyExtraArgs }
            Invoke-LdoTrivy @trivyParams
        }

        if ($doPlan) {
            Invoke-LdoTerraformPlan -CodePath $folder -PlanFile $TerraformPlanFileName -PlanArgs $TerraformPlanExtraArgs
        }
        elseif ($doPlanDestroy) {
            Invoke-LdoTerraformPlanDestroy -CodePath $folder -PlanFile $TerraformDestroyPlanFileName -PlanArgs $TerraformPlanDestroyExtraArgs
        }

        # Policy-check the plan JSON with Conftest. Warn rules are informational and do not fail
        # the run unless conftest-fail-on-warn is set; deny rules always fail.
        if ($doPlan -and $doConftest) {
            $planJson = Convert-LdoTerraformPlanToJson -CodePath $folder -PlanFile $TerraformPlanFileName -PassThru
            $conftestParams = @{ PlanJsonPath = $planJson; PolicyPath = $conftestPolicyDir }
            if ($doConftestFailOnWarn) { $conftestParams.FailOnWarn = $true }
            Invoke-LdoConftest @conftestParams
        }

        # Re-show the lint/scan/policy findings now, after planning and before any apply, so they
        # are easy to read out of the verbose logs and reviewed before the change is made. Skipped
        # on a destroy run, where no gates ran (so there is nothing to summarise).
        if ($prettyPrintFindings) {
            Show-LdoFindingsSummary
        }

        if ($doApply) {
            Invoke-LdoTerraformApply -CodePath $folder -PlanFile $TerraformPlanFileName -SkipApprove -ApplyArgs $TerraformApplyExtraArgs
        }
        elseif ($doDestroy) {
            Invoke-LdoTerraformDestroy -CodePath $folder -PlanFile $TerraformDestroyPlanFileName -SkipApprove -DestroyArgs $TerraformDestroyExtraArgs
        }

        Write-LdoLog -Level SUCCESS -Message "Stack completed: $folder" -InvocationName $invocation -Data @{ stack = $folder }
    }

    Write-LdoLog -Level SUCCESS -Message "terraform-aws run completed for $($processedStacks.Count) stack(s)." -InvocationName $invocation
}
catch {
    Write-LdoLog -Level ERROR -Message "Run failed: $($_.Exception.Message)" -InvocationName $invocation
    exit 1
}
finally {
    if ($doDeletePlanFiles) {
        $patterns = @($TerraformPlanFileName, "$TerraformPlanFileName.json", $TerraformDestroyPlanFileName, "$TerraformDestroyPlanFileName.json")
        foreach ($folder in $processedStacks) {
            foreach ($pattern in $patterns) {
                $file = Join-Path $folder $pattern
                if (Test-Path $file) {
                    Remove-Item $file -Force -ErrorAction SilentlyContinue
                    Write-LdoLog -Level DEBUG -Message "Deleted plan file: $file" -InvocationName $invocation
                }
            }
        }
    }

    # Remove the shallow policy clone if this run created one.
    if ($conftestTempClone -and (Test-Path $conftestTempClone)) {
        Remove-Item $conftestTempClone -Recurse -Force -ErrorAction SilentlyContinue
    }

    $env:TF_LOG = $null
    Set-Location $currentWorkingDirectory
}
