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
Filename: "{sys}\sc.exe"; Parameters: "stop VNEVpn"; Flags: runhidden waituntilterminated
Filename: "{sys}\sc.exe"; Parameters: "delete VNEVpn"; Flags: runhidden waituntilterminated
