# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
# Run only on a clean Windows CI worker. Never replace an existing installation.
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$root = Resolve-Path "$PSScriptRoot/../.."
$installer = Get-Item "$root/build/windows/egcl-*-setup.exe"
$dest = Join-Path $env:LOCALAPPDATA 'Programs/EGCL'
$key = 'HKCU:/Software/Microsoft/Windows/CurrentVersion/Uninstall/EGCL'
$shortcut = Join-Path ([Environment]::GetFolderPath('Programs')) 'Evergreen Common Lisp.lnk'
if ((Test-Path $dest) -or (Test-Path $key) -or (Test-Path $shortcut)) {
    throw 'EGCL is already installed'
}
function Invoke-SilentInstaller($path) {
    $proc = Start-Process -FilePath $path -ArgumentList '/S' -Wait -PassThru
    if ($proc.ExitCode -ne 0) { throw "$path failed with exit code $($proc.ExitCode)" }
}
$work = New-Item -ItemType Directory -Path "$env:RUNNER_TEMP/EGCL test $([guid]::NewGuid())"
Copy-Item "$PSScriptRoot/smoke.lisp" $work
Push-Location $work
try {
    Invoke-SilentInstaller $installer.FullName
    $exe = Join-Path $dest 'egcl.exe'
    $version = (Get-ItemProperty $key).DisplayVersion
    if (!(Test-Path $shortcut) -or (& $exe --version) -ne "Evergreen Common Lisp $version") {
        throw 'Incorrect EGCL installation'
    }
    python "$PSScriptRoot/promotion.py" $exe
    & $exe --no-init --load smoke.lisp
    if ((Test-Path 'sample λ.lisp') -or !(Test-Path 'sample λ.fasl')) { throw 'Missing FASL' }
    & $exe --no-init --load 'sample λ.fasl' `
        --eval '(assert (= 42 (windows-answer 38)))' `
        --eval '(defun show-answer () (format t "Saved EGCL ~A~%" (windows-answer 38)))' `
        --eval '(egcl-ext:save-lisp-and-die "sample.exe" :application t :executable t :toplevel (function show-answer))'
    Set-Content "$dest/private.lisp" ';; User file'
    Invoke-SilentInstaller "$dest/uninstall.exe"
    if ((Test-Path $exe) -or (Test-Path $key) -or (Test-Path $shortcut) -or
        (Test-Path "$dest/uninstall.exe") -or !(Test-Path "$dest/private.lisp")) {
        throw 'Incomplete or destructive uninstall'
    }
    if ((& ./sample.exe) -ne 'Saved EGCL 42') { throw 'Saved application failed' }
} finally {
    Pop-Location
}
