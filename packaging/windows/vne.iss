[Setup]
AppId={{6676728D-C93E-4F39-9D87-8C766E198039}
AppName=VNE VPN
AppVersion=0.2.0
DefaultDirName={autopf}\VNE
DefaultGroupName=VNE VPN
OutputDir=out
OutputBaseFilename=VNE-Setup-Windows-x64
PrivilegesRequired=admin
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
Compression=lzma2
SolidCompression=yes
CloseApplications=yes
UninstallDisplayIcon={app}\vne_client.exe
[Files]
Source: "..\..\client\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: recursesubdirs ignoreversion
[Icons]
Name: "{group}\VNE VPN"; Filename: "{app}\vne_client.exe"
Name: "{autodesktop}\VNE VPN"; Filename: "{app}\vne_client.exe"
[Run]
Filename: "{sys}\sc.exe"; Parameters: "create VNEVpn binPath= ""\""{app}\vne-service.exe\"""" start= demand DisplayName= ""VNE VPN"""; Flags: runhidden waituntilterminated
Filename: "{sys}\sc.exe"; Parameters: "sidtype VNEVpn unrestricted"; Flags: runhidden waituntilterminated
Filename: "{sys}\sc.exe"; Parameters: "start VNEVpn"; Flags: runhidden waituntilterminated
Filename: "{app}\vne_client.exe"; Description: "Открыть VNE VPN"; Flags: postinstall nowait skipifsilent
[UninstallRun]
Filename: "{sys}\sc.exe"; Parameters: "stop VNEVpn"; Flags: runhidden waituntilterminated; RunOnceId: "StopVNEVpn"
Filename: "{sys}\sc.exe"; Parameters: "delete VNEVpn"; Flags: runhidden waituntilterminated; RunOnceId: "DeleteVNEVpn"
[Code]
type
  TVneServiceStatus = record
    ServiceType, CurrentState, ControlsAccepted, Win32ExitCode,
      ServiceSpecificExitCode, CheckPoint, WaitHint: LongWord;
  end;

function OpenSCManager(Name, Database: Integer; Access: LongWord): THandle;
  external 'OpenSCManagerW@advapi32.dll stdcall';
function OpenService(Manager: THandle; Name: String; Access: LongWord): THandle;
  external 'OpenServiceW@advapi32.dll stdcall';
function QueryServiceStatus(Service: THandle; var Status: TVneServiceStatus): Boolean;
  external 'QueryServiceStatus@advapi32.dll stdcall';
function ControlService(Service: THandle; Control: LongWord; var Status: TVneServiceStatus): Boolean;
  external 'ControlService@advapi32.dll stdcall';
function CloseServiceHandle(Handle: THandle): Boolean;
  external 'CloseServiceHandle@advapi32.dll stdcall';

function StopVneService(): Boolean;
var
  Manager, Service: THandle;
  Status: TVneServiceStatus;
  I: Integer;
begin
  Result := False;
  Manager := OpenSCManager(0, 0, 1);
  if Manager = 0 then Exit;
  Service := OpenService(Manager, 'VNEVpn', 4 or 32);
  if Service = 0 then begin
    Result := not RegKeyExists(HKLM, 'SYSTEM\CurrentControlSet\Services\VNEVpn');
    CloseServiceHandle(Manager);
    Exit;
  end;
  if QueryServiceStatus(Service, Status) then begin
    if Status.CurrentState <> 1 then ControlService(Service, 1, Status);
    for I := 1 to 120 do begin
      if not QueryServiceStatus(Service, Status) then Break;
      if Status.CurrentState = 1 then begin Result := True; Break; end;
      Sleep(250);
    end;
  end;
  CloseServiceHandle(Service);
  CloseServiceHandle(Manager);
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
begin
  Result := '';
  if not StopVneService() then
    Result := 'Не удалось остановить службу VNE. Закройте VNE и повторите установку.';
end;

function InitializeUninstall(): Boolean;
begin
  Result := StopVneService();
end;
