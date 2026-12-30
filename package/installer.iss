; Built by package.ps1, which passes Version, Source (the staged files) and Output.
#define AppId "{{BBC015B9-66E4-4896-8BD0-0FF1C8C682E9}"

[Setup]
AppId={#AppId}
AppName=VecPeek
AppVersion={#Version}
AppVerName=VecPeek {#Version}
AppPublisher=Mazen Omar
VersionInfoVersion={#Version}
UninstallDisplayName=VecPeek (SVG thumbnails)
UninstallDisplayIcon={sys}\imageres.dll,67
; For the current user only, so no admin rights are needed.
PrivilegesRequired=lowest
DefaultDirName={localappdata}\Programs\VecPeek
DisableDirPage=yes
DisableProgramGroupPage=yes
; Explorer on ARM can't load an x64 DLL, so x64os rather than x64compatible.
ArchitecturesAllowed=x64os
ArchitecturesInstallIn64BitMode=x64os
MinVersion=10.0
WizardStyle=modern
Compression=lzma2/max
SolidCompression=yes
OutputDir={#Output}
OutputBaseFilename=VecPeek-{#Version}-x64-setup
; A DLL in use is renamed out of the way below, so nothing has to be closed.
CloseApplications=no

[Files]
Source: "{#Source}\vecpeek.dll"; DestDir: "{app}"; Flags: ignoreversion regserver
Source: "{#Source}\LICENSES.txt"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#Source}\LICENSE"; DestDir: "{app}"; Flags: ignoreversion skipifsourcedoesntexist

[InstallDelete]
; Left by install.cmd from the zip, which uses the same folder.
Type: files; Name: "{app}\uninstall.cmd"
Type: files; Name: "{app}\*.old"

[UninstallDelete]
Type: files; Name: "{app}\*.old"

[Messages]
FinishedLabelNoIcons=VecPeek is installed. Open a folder with SVG files to see their thumbnails.%n%nFiles you viewed before may show old icons: run Disk Cleanup and tick Thumbnails.

[Code]
{ PowerToys uses the same registry entry, and clears it when its setting is turned off. }
function InitializeSetup: Boolean;
var
  Handler: String;
begin
  Result := True;
  if RegQueryStringValue(HKCU, 'Software\Classes\.svg\ShellEx\{E357FCCD-A995-4576-B01F-234630154E96}', '', Handler)
    and (CompareText(Handler, '{10144713-1526-46C9-88DA-1FB52807A9FF}') = 0) then
    Result := SuppressibleMsgBox('PowerToys is making your SVG thumbnails now.' + #13#10#13#10 +
      'First turn off "SVG thumbnails" in PowerToys under File Explorer add-ons, then click OK. ' +
      'If you turn it off later, VecPeek stops working until you install it again.', mbInformation, MB_OKCANCEL, IDOK) = IDOK;
end;

{ Windows allows renaming a loaded DLL, but not overwriting or deleting it. }
procedure MoveAside(const Dll: String);
begin
  if FileExists(Dll) and not DeleteFile(Dll) then
    RenameFile(Dll, ExtractFilePath(Dll) + 'vecpeek-' + GetDateTimeString('yyyymmddhhnnss', #0, #0) + '.old');
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
begin
  MoveAside(ExpandConstant('{app}\vecpeek.dll'));
  Result := '';
end;
