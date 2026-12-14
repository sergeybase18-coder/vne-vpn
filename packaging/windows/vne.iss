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
SetupIconFile=..\..\branding\windows\app_icon.ico
[Files]
Source: "..\..\client\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: recursesubdirs ignoreversion
[Icons]
; Ярлыки запускают VNE через задачу планировщика с наивысшими правами:
; служба VPN принимает команды только от администратора, а так окно
; «Контроль учётных записей» не появляется при каждом запуске (D-024).
Name: "{group}\VNE VPN"; Filename: "{sys}\schtasks.exe"; Parameters: "/run /tn ""VNE VPN"""; IconFilename: "{app}\vne_client.exe"; Flags: runminimized
Name: "{autodesktop}\VNE VPN"; Filename: "{sys}\schtasks.exe"; Parameters: "/run /tn ""VNE VPN"""; IconFilename: "{app}\vne_client.exe"; Flags: runminimized
[Run]
Filename: "{sys}\sc.exe"; Parameters: "create VNEVpn binPath= ""\""{app}\vne-service.exe\"""" start= demand DisplayName= ""VNE VPN"""; Flags: runhidden waituntilterminated
Filename: "{sys}\sc.exe"; Parameters: "sidtype VNEVpn unrestricted"; Flags: runhidden waituntilterminated
Filename: "{sys}\sc.exe"; Parameters: "failure VNEVpn reset= 86400 actions= restart/1000/restart/5000/restart/10000"; Flags: runhidden waituntilterminated
Filename: "{sys}\sc.exe"; Parameters: "start VNEVpn"; Flags: runhidden waituntilterminated
Filename: "{sys}\schtasks.exe"; Parameters: "/create /f /tn ""VNE VPN"" /tr ""\""{app}\vne_client.exe\"""" /sc once /st 00:00 /sd 01/01/2000 /rl highest"; Flags: runhidden waituntilterminated
Filename: "{sys}\schtasks.exe"; Parameters: "/run /tn ""VNE VPN"""; Description: "Открыть VNE VPN"; Flags: postinstall nowait skipifsilent runhidden
[UninstallRun]
Filename: "{sys}\schtasks.exe"; Parameters: "/delete /f /tn ""VNE VPN"""; Flags: runhidden waituntilterminated; RunOnceId: "DeleteVNETask"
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
var
  Code: Integer;
begin
  Result := '';
  if not StopVneService() then begin
    Result := 'Не удалось остановить службу VNE. Закройте VNE и повторите установку.';
    Exit;
  end;
  // Use the new bundled helper even if an old installed service was damaged.
  ExtractTemporaryFile('vne-service.exe');
  if not Exec(ExpandConstant('{tmp}\vne-service.exe'), '-clear-guard', '', SW_HIDE, ewWaitUntilTerminated, Code) then
    Result := 'Не удалось запустить очистку защиты VNE.'
  else if Code <> 0 then
    Result := 'Не удалось снять прежнюю блокировку VNE. Установка остановлена.';
end;

function InitializeUninstall(): Boolean;
var
  Code: Integer;
begin
  Result := StopVneService();
  if Result and FileExists(ExpandConstant('{app}\vne-service.exe')) then
    Result := Exec(ExpandConstant('{app}\vne-service.exe'), '-clear-guard', '', SW_HIDE, ewWaitUntilTerminated, Code) and (Code = 0);
end;
