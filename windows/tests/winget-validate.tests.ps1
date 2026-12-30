# Static contract tests for the winget validate retry in the Windows MSI
# packaging job.
#
# The retry guard for the WindowsApps alias launch failure lives in the
# "Generate and validate the winget manifest" step of
# .github/workflows/ci.yml, a pwsh snippet no gate executes directly: the
# Pester coverage figure measures HotshotCapture.psm1 alone, PSScriptAnalyzer
# parses the windows/ and packaging/ trees only, and the step itself runs
# only inside a windows-latest MSI-packaging run. A dropped retry would
# therefore pass every check and wait for the next alias-launch transient
# (#537), and a retry broad enough to mask a real manifest error would pass
# until the next broken manifest slipped through.
#
# Like windows/tests/hotshot.ahk.tests.ps1, which reads hotshot.ahk because
# AutoHotkey is not installed on the runners, this suite reads the workflow
# and pins the step's retry contract.
#
# Plain file reads only, so the suite runs on any host that runs Pester.

BeforeAll {
    $repoRoot = Join-Path (Join-Path $PSScriptRoot '..') '..'
    $script:CiYml = Join-Path $repoRoot '.github/workflows/ci.yml'
    $lines = @(Get-Content $script:CiYml)

    # Slice the step: from its name line to its run: | block, then to the
    # first line indented less than the block scalar's 10 spaces (the next
    # step key or job key), so the pins below cannot match text from any
    # other part of the workflow.
    $nameIdx = -1
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '^\s*- name: Generate and validate the winget manifest\s*$') {
            $nameIdx = $i
            break
        }
    }
    if ($nameIdx -lt 0) {
        throw 'ci.yml has no "Generate and validate the winget manifest" step'
    }
    $runIdx = -1
    for ($i = $nameIdx; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '^\s*run: \|\s*$') {
            $runIdx = $i
            break
        }
    }
    if ($runIdx -lt 0) {
        throw 'the winget manifest step has no run: | block'
    }
    $end = $lines.Count
    for ($i = $runIdx + 1; $i -lt $lines.Count; $i++) {
        # Body lines carry the block's 10-space indentation; anything
        # shallower ends the step (empty lines stay in the body).
        if ($lines[$i] -match '^\s{0,9}\S') {
            $end = $i
            break
        }
    }
    # De-indent so the pins match the script text, not its YAML nesting.
    $script:Step = @($lines[($runIdx + 1)..($end - 1)] |
        ForEach-Object { $_ -replace '^ {10}', '' }) -join "`n"
}

Describe 'winget validate step retry contract' {
    It 'invokes winget validate inside a bounded retry loop' {
        # The invocation must sit in the do/while loop — the same shape the
        # gallery-install retries in the Pester and PSScriptAnalyzer jobs
        # use — bounded at 3 attempts, so an alias-launch transient costs a
        # retry, not a red job on an unrelated PR.
        $script:Step | Should -Match '(?s)do \{.*winget validate --manifest winget-manifest --disable-interactivity.*\} while \(\$true\)'
        $script:Step | Should -Match '\$attempt -ge 3'
    }

    It 'recognizes the WindowsApps alias launch failure by both of its signs' {
        # The guard must key on the `Unrecognized command:` line and on
        # exit 0x8A150002 (-1978335230, invalid command line): the runner's
        # winget alias intermittently launches the client with its own
        # alias path as the command word and never validates the manifest.
        $script:Step | Should -Match 'Unrecognized command'
        $script:Step | Should -Match '\$validateExit -eq -1978335230'
    }

    It 'fails the job when the alias launch failure persists' {
        # Retrying must not swallow the failure: the loop throws once the
        # attempts are exhausted, so a persistently garbled invocation
        # still fails the step instead of passing silently.
        $script:Step | Should -Match '(?s)if \(\$attempt -ge 3\) \{\s*throw'
    }

    It 'still fails the job on every other warning and error' {
        # The checks after the loop stay the step's verdict: any warning
        # but the tolerated schema-header one throws, and so does any exit
        # code but 0 and the tolerated -1978335192, so widening the retry
        # cannot mask a real manifest defect.
        $script:Step | Should -Match 'Manifest Warning: \*'
        $script:Step | Should -Match 'throw "winget validate emitted unexpected warnings'
        $script:Step | Should -Match 'if \(\$validateExit -ne 0 -and \$validateExit -ne -1978335192\) \{'
    }
}
