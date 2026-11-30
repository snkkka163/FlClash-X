import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

class DesktopInstalledApp {
  const DesktopInstalledApp({
    required this.name,
    required this.processName,
    required this.executablePath,
  });

  final String name;
  final String processName;
  final String executablePath;

  List<String> get searchFields => [name, processName, executablePath];
}

class DesktopInstalledApps {
  DesktopInstalledApps._();

  static List<DesktopInstalledApp>? _cache;

  static Future<List<DesktopInstalledApp>> load({
    bool forceRefresh = false,
  }) async {
    if (!forceRefresh && _cache != null) {
      return _cache!;
    }
    final apps = switch (Platform.operatingSystem) {
      'windows' => await _loadWindowsApps(),
      'macos' => await _loadMacOSApps(),
      'linux' => await _loadLinuxApps(),
      _ => const <DesktopInstalledApp>[],
    };
    _cache = List.unmodifiable(apps);
    return _cache!;
  }

  static Future<List<DesktopInstalledApp>> _loadWindowsApps() async {
    const script = r'''
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = [System.Text.Encoding]::UTF8
$seen = @{}
$items = New-Object System.Collections.Generic.List[object]

function Add-App([string]$name, [string]$exePath) {
  if ([string]::IsNullOrWhiteSpace($exePath)) { return }
  $clean = $exePath.Trim().Trim('"')
  if ($clean -match '^(.+?\.exe)(?:,|\s|$)') {
    $clean = $Matches[1]
  }
  $clean = [Environment]::ExpandEnvironmentVariables($clean)
  if (-not $clean.EndsWith('.exe', [System.StringComparison]::OrdinalIgnoreCase)) { return }
  if (-not (Test-Path -LiteralPath $clean -PathType Leaf)) { return }
  $fileName = [System.IO.Path]::GetFileName($clean)
  if ($fileName -match '(?i)(unins|uninstall|setup|update|helper|crash|reporter|elevate)') { return }
  $key = $clean.ToLowerInvariant()
  if ($seen.ContainsKey($key)) { return }
  $seen[$key] = $true
  $displayName = if ([string]::IsNullOrWhiteSpace($name)) {
    [System.IO.Path]::GetFileNameWithoutExtension($clean)
  } else {
    $name.Trim()
  }
  $items.Add([PSCustomObject]@{
    name = $displayName
    process = $fileName
    path = $clean
  })
}

try {
  $shell = New-Object -ComObject WScript.Shell
  $startDirs = @(
    "$env:ProgramData\Microsoft\Windows\Start Menu\Programs",
    "$env:APPDATA\Microsoft\Windows\Start Menu\Programs"
  )
  foreach ($dir in $startDirs) {
    if (Test-Path -LiteralPath $dir) {
      Get-ChildItem -LiteralPath $dir -Filter '*.lnk' -Recurse -ErrorAction SilentlyContinue | ForEach-Object {
        try {
          $sc = $shell.CreateShortcut($_.FullName)
          Add-App ([System.IO.Path]::GetFileNameWithoutExtension($_.Name)) $sc.TargetPath
        } catch {}
      }
    }
  }
} catch {}

$regPaths = @(
  'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
  'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
  'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
)
foreach ($rp in $regPaths) {
  Get-ItemProperty -Path $rp -ErrorAction SilentlyContinue | ForEach-Object {
    if ($_.DisplayName -and $_.DisplayIcon) {
      Add-App $_.DisplayName $_.DisplayIcon
    }
  }
}

$appPaths = @(
  'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\*',
  'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\*'
)
foreach ($ap in $appPaths) {
  Get-ItemProperty -Path $ap -ErrorAction SilentlyContinue | ForEach-Object {
    $exe = $_.'(default)'
    if ($exe) {
      Add-App ([System.IO.Path]::GetFileNameWithoutExtension($_.PSChildName)) $exe
    }
  }
}

$sorted = $items | Sort-Object name
if ($sorted.Count -eq 0) {
  '[]'
} else {
  @($sorted) | ConvertTo-Json -Compress
}
''';
    try {
      final result = await Process.run(
        'powershell',
        [
          '-NoProfile',
          '-NonInteractive',
          '-ExecutionPolicy',
          'Bypass',
          '-Command',
          script,
        ],
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      );
      if (result.exitCode != 0) {
        return const [];
      }
      final raw = (result.stdout as String).trim();
      if (raw.isEmpty) {
        return const [];
      }
      final decoded = json.decode(raw);
      final list = decoded is List
          ? decoded
          : decoded is Map
          ? [decoded]
          : const <Object?>[];
      return [
        for (final item in list)
          if (item is Map)
            DesktopInstalledApp(
              name: (item['name'] as String?) ?? '',
              processName: (item['process'] as String?) ?? '',
              executablePath: (item['path'] as String?) ?? '',
            ),
      ];
    } catch (_) {
      return const [];
    }
  }

  static Future<List<DesktopInstalledApp>> _loadMacOSApps() async {
    final home = Platform.environment['HOME'];
    final dirs = [
      Directory('/Applications'),
      if (home != null && home.isNotEmpty) Directory(p.join(home, 'Applications')),
    ];
    final seen = <String>{};
    final apps = <DesktopInstalledApp>[];
    for (final dir in dirs) {
      if (!await dir.exists()) {
        continue;
      }
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is! Directory || !entity.path.endsWith('.app')) {
          continue;
        }
        final appName = p.basenameWithoutExtension(entity.path);
        final macOsDir = Directory(p.join(entity.path, 'Contents', 'MacOS'));
        String execPath = entity.path;
        String processName = appName;
        if (await macOsDir.exists()) {
          await for (final bin in macOsDir.list(followLinks: false)) {
            if (bin is File) {
              execPath = bin.path;
              processName = p.basename(bin.path);
              break;
            }
          }
        }
        if (seen.add(execPath.toLowerCase())) {
          apps.add(
            DesktopInstalledApp(
              name: appName,
              processName: processName,
              executablePath: execPath,
            ),
          );
        }
      }
    }
    apps.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return apps;
  }

  static Future<List<DesktopInstalledApp>> _loadLinuxApps() async {
    final home = Platform.environment['HOME'];
    final dirs = [
      Directory('/usr/share/applications'),
      if (home != null && home.isNotEmpty)
        Directory(p.join(home, '.local', 'share', 'applications')),
    ];
    final seen = <String>{};
    final apps = <DesktopInstalledApp>[];
    for (final dir in dirs) {
      if (!await dir.exists()) {
        continue;
      }
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is! File || !entity.path.endsWith('.desktop')) {
          continue;
        }
        try {
          final lines = await entity.readAsLines();
          String? name;
          String? execLine;
          var inDesktopEntry = false;
          for (final line in lines) {
            final trimmed = line.trim();
            if (trimmed.startsWith('[')) {
              inDesktopEntry = trimmed == '[Desktop Entry]';
              continue;
            }
            if (!inDesktopEntry) {
              continue;
            }
            if (name == null && trimmed.startsWith('Name=')) {
              name = trimmed.substring(5).trim();
            } else if (execLine == null && trimmed.startsWith('Exec=')) {
              execLine = trimmed.substring(5).trim();
            }
          }
          if (name == null || execLine == null || execLine.isEmpty) {
            continue;
          }
          final firstToken = execLine.split(RegExp(r'\s+')).first.replaceAll('"', '');
          final proc = p.basename(firstToken);
          if (proc.isNotEmpty && seen.add(proc.toLowerCase())) {
            apps.add(
              DesktopInstalledApp(
                name: name,
                processName: proc,
                executablePath: firstToken,
              ),
            );
          }
        } catch (_) {}
      }
    }
    apps.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return apps;
  }
}
