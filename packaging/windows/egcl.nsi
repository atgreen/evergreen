; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
Unicode true
!include "x64.nsh"
!define PRODUCT "Evergreen Common Lisp"
!define KEY "Software\Microsoft\Windows\CurrentVersion\Uninstall\EGCL"
Name "${PRODUCT} ${VERSION} (x64)"
OutFile "egcl-${VERSION}-windows-x64-setup.exe"
RequestExecutionLevel user
InstallDir "$LOCALAPPDATA\Programs\EGCL"
SetCompressor /SOLID lzma
Page instfiles
UninstPage uninstConfirm
UninstPage instfiles

Function .onInit
  ${IfNot} ${RunningX64}
    MessageBox MB_ICONSTOP "EGCL requires 64-bit Windows."
    Abort
  ${EndIf}
FunctionEnd

Section "EGCL"
  SetRegView 64
  SetOutPath "$INSTDIR"
  File "egcl.exe"
  File "LICENSE"
  File "LICENSE.classpath-exception"
  WriteUninstaller "$INSTDIR\uninstall.exe"
  SetOutPath "$PROFILE"
  CreateShortcut "$SMPROGRAMS\${PRODUCT}.lnk" "$INSTDIR\egcl.exe"
  WriteRegStr HKCU "${KEY}" "DisplayName" "${PRODUCT} (x64)"
  WriteRegStr HKCU "${KEY}" "DisplayVersion" "${VERSION}"
  WriteRegStr HKCU "${KEY}" "InstallLocation" "$INSTDIR"
  WriteRegStr HKCU "${KEY}" "UninstallString" '"$INSTDIR\uninstall.exe"'
  WriteRegStr HKCU "${KEY}" "QuietUninstallString" '"$INSTDIR\uninstall.exe" /S'
  WriteRegDWORD HKCU "${KEY}" "NoModify" 1
  WriteRegDWORD HKCU "${KEY}" "NoRepair" 1
SectionEnd

Section "Uninstall"
  SetRegView 64
  DeleteRegKey HKCU "${KEY}"
  Delete "$SMPROGRAMS\${PRODUCT}.lnk"
  Delete "$INSTDIR\egcl.exe"
  Delete "$INSTDIR\LICENSE"
  Delete "$INSTDIR\LICENSE.classpath-exception"
  Delete "$INSTDIR\uninstall.exe"
  RMDir "$INSTDIR"
SectionEnd
