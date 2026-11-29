#define MyAppName "哔哩助理"
#define MyAppVersion "1.0.0"
#define MyAppPublisher "BiliCopilot"
#define MyAppExeName "BiliCopilot.UI.exe"
#define SourceDir "C:\Users\Janlhin\WorkBuddy\2026-11-28-00-02-35\Bili.Copilot\src\Desktop\BiliCopilot.UI\bin\Release\net10.0-windows10.0.22621.0\win-x64\portable"
[Setup]
AppId={{7A9E1C4D-6F2B-4C8A-9D31-5B8F0A2E7C10}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppPublisher={#MyAppPublisher}
DefaultDirName={userpf}\BiliCopilot
DefaultGroupName={#MyAppName}
PrivilegesRequired=lowest
DisableProgramGroupPage=yes
OutputDir=C:\Users\Janlhin\WorkBuddy\2026-11-28-00-02-35\Bili.Copilot
OutputBaseFilename=BiliCopilot_Setup
Compression=lzma2/max
SolidCompression=yes
UninstallDisplayIcon={app}\{#MyAppExeName}
WizardStyle=modern

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "创建桌面快捷方式"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[Files]
Source: "{#SourceDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"
Name: "{userdesktop}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; Tasks: desktopicon

[Run]
Filename: "{app}\{#MyAppExeName}"; Description: "{cm:LaunchProgram,{#StringChange(MyAppName, '&', '&&')}}"; Flags: nowait postinstall skipifsilent
