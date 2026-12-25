Unicode true
!include "MUI2.nsh"

Name "梅花转译 2.5.0"
OutFile "${OUT_FILE}"
InstallDir "$LOCALAPPDATA\Programs\PlumTranslate"
InstallDirRegKey HKCU "Software\PlumTranslate" "InstallDir"
RequestExecutionLevel user
SetCompressor /SOLID lzma

!define MUI_ICON "assets\plum.ico"
!define MUI_UNICON "assets\plum.ico"

!insertmacro MUI_PAGE_WELCOME
!insertmacro MUI_PAGE_DIRECTORY
!insertmacro MUI_PAGE_INSTFILES
!define MUI_FINISHPAGE_RUN "$INSTDIR\PlumTranslate.exe"
!insertmacro MUI_PAGE_FINISH

!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES

!insertmacro MUI_LANGUAGE "SimpChinese"
!insertmacro MUI_LANGUAGE "English"

Section "梅花转译" SecMain
  SetOutPath "$INSTDIR"
  File "build\PlumTranslate.exe"
  File "assets\plum.ico"
  File "..\LICENSE"
  File "README-WINDOWS.txt"

  CreateDirectory "$SMPROGRAMS\梅花转译"
  CreateShortcut "$SMPROGRAMS\梅花转译\梅花转译.lnk" "$INSTDIR\PlumTranslate.exe" "" "$INSTDIR\plum.ico"
  CreateShortcut "$SMPROGRAMS\梅花转译\卸载梅花转译.lnk" "$INSTDIR\Uninstall.exe"
  CreateShortcut "$DESKTOP\梅花转译.lnk" "$INSTDIR\PlumTranslate.exe" "" "$INSTDIR\plum.ico"

  WriteRegStr HKCU "Software\PlumTranslate" "InstallDir" "$INSTDIR"
  WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\PlumTranslate" "DisplayName" "梅花转译 2.5.0"
  WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\PlumTranslate" "UninstallString" "$INSTDIR\Uninstall.exe"
  WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\PlumTranslate" "DisplayIcon" "$INSTDIR\plum.ico"
  WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\PlumTranslate" "DisplayVersion" "2.5.0"
  WriteUninstaller "$INSTDIR\Uninstall.exe"
SectionEnd

Section "Uninstall"
  Delete "$SMPROGRAMS\梅花转译\梅花转译.lnk"
  Delete "$SMPROGRAMS\梅花转译\卸载梅花转译.lnk"
  RMDir "$SMPROGRAMS\梅花转译"
  Delete "$DESKTOP\梅花转译.lnk"
  Delete "$INSTDIR\PlumTranslate.exe"
  Delete "$INSTDIR\plum.ico"
  Delete "$INSTDIR\LICENSE"
  Delete "$INSTDIR\README-WINDOWS.txt"
  Delete "$INSTDIR\Uninstall.exe"
  RMDir "$INSTDIR"
  DeleteRegKey HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\PlumTranslate"
  DeleteRegKey HKCU "Software\PlumTranslate"
SectionEnd
