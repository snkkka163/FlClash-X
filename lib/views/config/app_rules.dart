import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/common/installed_apps.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/features/features.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

const _appRuleItemHeight = 76.0;
const _customNodeOption = '';

class AppRulesView extends ConsumerStatefulWidget {
  const AppRulesView({super.key});

  @override
  ConsumerState<AppRulesView> createState() => _AppRulesViewState();
}

class _AppRulesViewState extends ConsumerState<AppRulesView> {
  var _query = SearchQuery('');
  final _searchTexts = Expando<String>();

  List<AppRule> _visibleRules(List<AppRule> rules) {
    return rules
        .whereMatches(_query, (rule) => rule.searchFields, texts: _searchTexts)
        .toList();
  }

  void _handleSearch(String query) {
    setState(() {
      _query = SearchQuery(query);
    });
  }

  Future<void> _handleAddOrUpdate([AppRule? rule]) async {
    final res = await showFormSheet<AppRule>(
      context: context,
      builder: (_) => _AppRuleForm(rule: rule),
    );
    if (res == null || !mounted) {
      return;
    }
    ref.read(appRulesProvider.notifier).put(res);
  }

  Future<void> _handleDelete(AppRule rule) async {
    final appLocalizations = context.appLocalizations;
    final confirmed = await dialogs.showMessage(
      title: appLocalizations.tip,
      message: TextSpan(
        text: appLocalizations.deleteTip(rule.displayName),
      ),
      destructive: true,
      confirmText: appLocalizations.delete,
    );
    if (confirmed != true || !mounted) {
      return;
    }
    ref.read(appRulesProvider.notifier).delete(rule.id);
  }

  EdgeInsets _listPadding(BuildContext context) => EdgeInsets.fromLTRB(
    16,
    context.contentTopPadding,
    16,
    16 + context.bottomInset,
  );

  Widget _buildRuleItem(List<AppRule> rules, int index) {
    final rule = rules[index];
    return ItemPositionProvider(
      key: ObjectKey(rule),
      position: ItemPosition.get(index, rules.length),
      child: _AppRuleItem(
        rule: rule,
        onToggle: (value) =>
            ref.read(appRulesProvider.notifier).setEnabled(rule.id, value),
        onEdit: () => _handleAddOrUpdate(rule),
        onDelete: () => _handleDelete(rule),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final appLocalizations = context.appLocalizations;
    final allRules = ref.watch(appRulesProvider);
    final rules = _visibleRules(allRules);
    final isSearching = _query.isNotEmpty;
    return Scaffold(
      title: appLocalizations.appRules,
      searchState: AppBarSearchState(onSearch: _handleSearch),
      actions: [
        IconButton(
          tooltip: appLocalizations.add,
          onPressed: _handleAddOrUpdate,
          icon: const GlyphIcon(AppGlyphs.addCircle),
        ),
      ],
      body: NullStatusSwitcher(
        isEmpty: rules.isEmpty,
        isSearching: isSearching,
        nullStatus: NullStatus(
          label: appLocalizations.nullTip(appLocalizations.appRules),
          description: appLocalizations.appRuleDesc,
          illustration: NullStatusIllustration.apps,
        ),
        child: Builder(
          builder: (context) => isSearching
              ? PrismListView(
                  padding: _listPadding(context),
                  itemBuilder: (_, index) => _buildRuleItem(rules, index),
                  itemExtent: _appRuleItemHeight,
                  itemCount: rules.length,
                )
              : PrismReorderableListView(
                  padding: _listPadding(context),
                  itemBuilder: (_, index) => ReorderDragStartListener(
                    key: ObjectKey(rules[index]),
                    index: index,
                    child: _buildRuleItem(rules, index),
                  ),
                  proxyDecorator: (child, index, animation) =>
                      commonProxyDecorator(
                        _buildRuleItem(rules, index),
                        index,
                        animation,
                      ),
                  itemExtent: _appRuleItemHeight,
                  itemCount: rules.length,
                  onReorderItem: (oldIndex, newIndex) => ref
                      .read(appRulesProvider.notifier)
                      .reorder(oldIndex, newIndex),
                ),
        ),
      ),
    );
  }
}

class _AppRuleItem extends StatelessWidget {
  const _AppRuleItem({
    required this.rule,
    required this.onToggle,
    required this.onEdit,
    required this.onDelete,
  });

  final AppRule rule;
  final ValueChanged<bool> onToggle;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final appLocalizations = context.appLocalizations;
    final colorScheme = context.colorScheme;
    final effectiveTarget = rule.effectiveTarget;
    final isDirect = effectiveTarget.toUpperCase() == RuleTarget.DIRECT.value;
    final chipColor = isDirect ? colorScheme.success : colorScheme.primary;
    return ContextMenuRegion(
      menuItems: [
        PopupMenuItem(
          glyph: AppGlyphs.edit,
          label: appLocalizations.edit,
          onPressed: onEdit,
        ),
        PopupMenuItem(
          danger: true,
          glyph: AppGlyphs.delete,
          label: appLocalizations.delete,
          onPressed: onDelete,
        ),
      ],
      child: DecorationListItem(
        contentPadding: EdgeInsetsDirectional.only(
          start: context.listInsets.leading,
          end: context.listInsets.trailing - Switch.edgeInset,
        ),
        leading: PackageIcon(packageName: rule.iconId, size: 40),
        title: Row(
          children: [
            Expanded(
              child: Text(
                rule.displayName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(width: 8),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 140),
              child: TonalChip(
                label: effectiveTarget,
                color: chipColor.opacity15,
                foregroundColor: chipColor,
              ),
            ),
          ],
        ),
        subtitle: TooltipText(
          text: Text(
            rule.process,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: context.listCaptionStyle.toJetBrainsMono,
          ),
        ),
        trailing: Switch(value: rule.enabled, onChanged: onToggle),
        onPressed: onEdit,
      ),
    );
  }
}

enum _AppRuleField { process, customNode }

typedef _RecentApp = ({
  String label,
  String process,
  String processPath,
});

class _AppRuleForm extends ConsumerStatefulWidget {
  const _AppRuleForm({this.rule});

  final AppRule? rule;

  @override
  ConsumerState<_AppRuleForm> createState() => _AppRuleFormState();
}

class _AppRuleFormState extends ConsumerState<_AppRuleForm> {
  late final TextEditingController _nameController;
  late final TextEditingController _processController;
  late final TextEditingController _customNodeController;
  late AppRuleMatchType _matchType;
  late String _target;
  late String _iconPath;
  late bool _enabled;
  bool _attempted = false;

  @override
  void initState() {
    super.initState();
    final rule = widget.rule;
    final options = _collectNodeOptions(ref.read(groupsProvider));
    final initialTarget =
        rule?.target ?? _defaultTarget(ref.read(groupsProvider));
    final isKnown = options.all.contains(initialTarget);
    _nameController = TextEditingController(text: rule?.name ?? '');
    _processController = TextEditingController(text: rule?.process ?? '');
    _customNodeController = TextEditingController(
      text: isKnown ? '' : initialTarget,
    );
    _matchType = rule?.matchType ?? AppRuleMatchType.processName;
    _target = isKnown ? initialTarget : _customNodeOption;
    _iconPath = rule?.iconPath ?? '';
    _enabled = rule?.enabled ?? true;
  }

  @override
  void dispose() {
    _nameController.dispose();
    _processController.dispose();
    _customNodeController.dispose();
    super.dispose();
  }

  static String _defaultTarget(List<Group> groups) {
    for (final group in groups) {
      if (group.name != GroupName.GLOBAL.name) {
        return group.name;
      }
    }
    if (groups.isNotEmpty) {
      return groups.first.name;
    }
    return RuleTarget.DIRECT.value;
  }

  static ({
    List<String> all,
    List<String> groups,
    List<String> nodes,
  })
  _collectNodeOptions(List<Group> groups) {
    final groupNames = <String>[];
    final seenGroups = <String>{RuleTarget.DIRECT.value};
    for (final group in groups) {
      if (seenGroups.add(group.name)) {
        groupNames.add(group.name);
      }
    }
    final nodeNames = <String>[];
    final seenNodes = <String>{...seenGroups, ...RuleTarget.ruleTargets};
    for (final group in groups) {
      for (final proxy in group.all) {
        if (seenNodes.add(proxy.name)) {
          nodeNames.add(proxy.name);
        }
      }
    }
    return (
      all: [
        RuleTarget.DIRECT.value,
        ...groupNames,
        ...nodeNames,
        _customNodeOption,
      ],
      groups: groupNames,
      nodes: nodeNames,
    );
  }

  List<_RecentApp> _recentApps() {
    final requests = ref.read(requestsProvider).list;
    final seen = <String>{};
    final result = <_RecentApp>[];
    for (final item in requests.reversed) {
      final process = item.metadata.process.trim();
      final processPath = item.metadata.processPath.trim();
      final key = process.isNotEmpty ? process : processPath;
      if (key.isEmpty || !seen.add(key)) {
        continue;
      }
      result.add((
        label: process.isNotEmpty ? process : processPath,
        process: process,
        processPath: processPath,
      ));
    }
    return result;
  }

  Future<void> _pickInstalledApp() async {
    if (system.isAndroid) {
      final picked = await showNestedSheet<Package>(
        context,
        builder: (_) => const _InstalledAppPickerSheet(),
      );
      if (picked == null || !mounted) {
        return;
      }
      setState(() {
        _matchType = AppRuleMatchType.processName;
        _processController.text = picked.packageName;
        _iconPath = picked.packageName;
        _nameController.text = picked.label;
      });
      return;
    }
    final picked = await showNestedSheet<DesktopInstalledApp>(
      context,
      builder: (_) => const _DesktopInstalledAppPickerSheet(),
    );
    if (picked == null || !mounted) {
      return;
    }
    setState(() {
      _matchType = AppRuleMatchType.processName;
      _processController.text = picked.processName;
      _iconPath = picked.executablePath;
      _nameController.text = picked.name;
    });
  }

  Future<void> _browseLocalApp() async {
    final file = await FilePicker.pickFile(
      type: system.isWindows ? FileType.custom : FileType.any,
      allowedExtensions: system.isWindows ? const ['exe'] : null,
    );
    final filePath = file?.path;
    if (filePath == null || filePath.isEmpty || !mounted) {
      return;
    }
    setState(() {
      _matchType = AppRuleMatchType.processName;
      _processController.text = p.basename(filePath);
      _iconPath = filePath;
      if (_nameController.text.trim().isEmpty) {
        _nameController.text = p.basenameWithoutExtension(filePath);
      }
    });
  }

  Future<void> _pickRecentApp(List<_RecentApp> recentApps) async {
    final picked = await showNestedSheet<_RecentApp>(
      context,
      builder: (_) => _RecentAppPickerSheet(apps: recentApps),
    );
    if (picked == null || !mounted) {
      return;
    }
    setState(() {
      if (picked.process.isNotEmpty) {
        _matchType = AppRuleMatchType.processName;
        _processController.text = picked.process;
      } else {
        _matchType = AppRuleMatchType.processPath;
        _processController.text = picked.processPath;
      }
      _iconPath = picked.processPath.isNotEmpty
          ? picked.processPath
          : picked.process;
      if (_nameController.text.trim().isEmpty) {
        _nameController.text = picked.label;
      }
    });
  }

  ({_AppRuleField field, String message})? _issue() {
    final appLocalizations = context.appLocalizations;
    if (_processController.text.trim().isEmpty) {
      return (
        field: _AppRuleField.process,
        message: appLocalizations.emptyTip(
          _matchType == AppRuleMatchType.processPath
              ? appLocalizations.processPath
              : appLocalizations.processName,
        ),
      );
    }
    if (_target == _customNodeOption &&
        _customNodeController.text.trim().isEmpty) {
      return (
        field: _AppRuleField.customNode,
        message: appLocalizations.emptyTip(appLocalizations.targetNode),
      );
    }
    return null;
  }

  void _handleSubmit() {
    if (_issue() != null) {
      setState(() {
        _attempted = true;
      });
      return;
    }
    final resolvedTarget = _target == _customNodeOption
        ? _customNodeController.text.trim()
        : _target;
    final process = _processController.text.trim();
    final name = _nameController.text.trim();
    final existing = widget.rule;
    final next = existing == null
        ? AppRule.create(
            name: name,
            process: process,
            iconPath: _iconPath,
            matchType: _matchType,
            target: resolvedTarget,
            enabled: _enabled,
          )
        : existing.copyWith(
            name: name,
            process: process,
            iconPath: _iconPath,
            matchType: _matchType,
            target: resolvedTarget,
            enabled: _enabled,
          );
    Navigator.of(context).pop(next);
  }

  @override
  Widget build(BuildContext context) {
    final appLocalizations = context.appLocalizations;
    final issue = _attempted ? _issue() : null;
    final groups = ref.watch(groupsProvider);
    final options = _collectNodeOptions(groups);
    final recentApps = _recentApps();
    final targetValue = options.all.contains(_target)
        ? _target
        : _customNodeOption;
    final sectionStarts = <String>{
      if (options.groups.isNotEmpty) options.groups.first,
      if (options.nodes.isNotEmpty) options.nodes.first,
      _customNodeOption,
    };
    return FormPage(
      title: widget.rule != null
          ? appLocalizations.editAppRule
          : appLocalizations.addAppRule,
      onSave: _handleSubmit,
      error: issue?.message,
      children: [
        generateSection(
          items: [
            ListItem(
              leading: const GlyphIcon(AppGlyphs.appsList),
              title: Text(appLocalizations.selectFromInstalledApps),
              onTap: _pickInstalledApp,
            ),
            if (system.isDesktop)
              ListItem(
                leading: const GlyphIcon(AppGlyphs.profiles),
                title: Text(appLocalizations.browseLocalApp),
                onTap: _browseLocalApp,
              ),
            if (recentApps.isNotEmpty)
              ListItem(
                leading: const GlyphIcon(AppGlyphs.requests),
                title: Text(appLocalizations.selectFromRecentApps),
                onTap: () => _pickRecentApp(recentApps),
              ),
          ],
        ),
        generateSection(
          title: appLocalizations.basicInfo,
          footer: appLocalizations.appRuleDesc,
          items: [
            FormRow(
              title: appLocalizations.enableAppRule,
              onPressed: () {
                setState(() {
                  _enabled = !_enabled;
                });
              },
              trailing: Switch(
                value: _enabled,
                onChanged: (value) {
                  setState(() {
                    _enabled = value;
                  });
                },
              ),
            ),
            ListItem<AppRuleMatchType>.options(
              title: Text(appLocalizations.matchType),
              options: AppRuleMatchType.values,
              value: _matchType,
              textBuilder: (type) => switch (type) {
                AppRuleMatchType.processName => appLocalizations.processName,
                AppRuleMatchType.processPath => appLocalizations.processPath,
              },
              onChanged: (value) {
                setState(() {
                  _matchType = value;
                });
              },
            ),
            FormRow(
              title: _matchType == AppRuleMatchType.processPath
                  ? appLocalizations.processPath
                  : appLocalizations.processName,
              invalid: issue?.field == _AppRuleField.process,
              trailing: FormRowTextField(
                controller: _processController,
                hintText: _matchType == AppRuleMatchType.processPath
                    ? appLocalizations.inputProcessPath
                    : appLocalizations.inputProcessName,
                autocorrect: false,
                inputFormatters: [
                  FilteringTextInputFormatter.singleLineFormatter,
                  FilteringTextInputFormatter.deny(','),
                  ...TextInputLimits.limit(TextInputLimits.rule),
                ],
                onChanged: (_) {
                  if (_attempted) {
                    setState(() {});
                  }
                },
                onFieldSubmitted: (_) => _handleSubmit(),
              ),
            ),
            FormRow(
              title: appLocalizations.appName,
              trailing: FormRowTextField(
                controller: _nameController,
                hintText: appLocalizations.inputAppName,
                inputFormatters: TextInputLimits.limit(TextInputLimits.name),
                onFieldSubmitted: (_) => _handleSubmit(),
              ),
            ),
            ListItem<String>.options(
              title: Text(appLocalizations.targetNode),
              options: options.all,
              value: targetValue,
              sectionStarts: sectionStarts,
              textBuilder: (value) => value == _customNodeOption
                  ? appLocalizations.customNode
                  : value,
              onChanged: (value) {
                setState(() {
                  _target = value;
                });
              },
            ),
            if (targetValue == _customNodeOption)
              FormRow(
                title: appLocalizations.customNode,
                invalid: issue?.field == _AppRuleField.customNode,
                trailing: FormRowTextField(
                  controller: _customNodeController,
                  hintText: appLocalizations.inputNodeName,
                  autofocus: true,
                  autocorrect: false,
                  inputFormatters: [
                    FilteringTextInputFormatter.singleLineFormatter,
                    FilteringTextInputFormatter.deny(','),
                    ...TextInputLimits.limit(TextInputLimits.name),
                  ],
                  onChanged: (_) {
                    if (_attempted) {
                      setState(() {});
                    }
                  },
                  onFieldSubmitted: (_) => _handleSubmit(),
                ),
              ),
          ],
        ),
      ],
    );
  }
}

class _DesktopInstalledAppPickerSheet extends StatefulWidget {
  const _DesktopInstalledAppPickerSheet();

  @override
  State<_DesktopInstalledAppPickerSheet> createState() =>
      _DesktopInstalledAppPickerSheetState();
}

class _DesktopInstalledAppPickerSheetState
    extends State<_DesktopInstalledAppPickerSheet> {
  var _query = SearchQuery('');
  var _loading = true;
  var _apps = const <DesktopInstalledApp>[];

  @override
  void initState() {
    super.initState();
    unawaited(_loadApps());
  }

  Future<void> _loadApps({bool forceRefresh = false}) async {
    if (mounted) {
      setState(() {
        _loading = true;
      });
    }
    final apps = await DesktopInstalledApps.load(forceRefresh: forceRefresh);
    if (!mounted) {
      return;
    }
    setState(() {
      _apps = apps;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final appLocalizations = context.appLocalizations;
    final apps = _apps
        .whereMatches(_query, (app) => app.searchFields)
        .toList();
    return Scaffold(
      title: appLocalizations.selectFromInstalledApps,
      searchState: AppBarSearchState(
        onSearch: (value) {
          setState(() {
            _query = SearchQuery(value);
          });
        },
      ),
      actions: [
        IconButton(
          tooltip: appLocalizations.update,
          onPressed: _loading ? null : () => _loadApps(forceRefresh: true),
          icon: const GlyphIcon(AppGlyphs.refresh),
        ),
      ],
      body: NullStatusSwitcher(
        isLoading: _loading,
        isEmpty: apps.isEmpty,
        isSearching: _query.isNotEmpty,
        nullStatus: NullStatus(
          label: appLocalizations.noData,
          illustration: NullStatusIllustration.apps,
        ),
        child: Builder(
          builder: (context) => PrismListView(
            padding: EdgeInsets.only(
              top: context.contentTopPadding,
              bottom: context.bottomInset,
            ),
            itemExtent: 72,
            itemCount: apps.length,
            itemBuilder: (_, index) {
              final app = apps[index];
              return ListItem(
                leading: PackageIcon(
                  packageName: app.executablePath,
                  size: 44,
                ),
                title: Text(
                  app.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  app.processName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                onTap: () => Navigator.of(context).pop(app),
              );
            },
          ),
        ),
      ),
    );
  }
}

class _InstalledAppPickerSheet extends ConsumerStatefulWidget {
  const _InstalledAppPickerSheet();

  @override
  ConsumerState<_InstalledAppPickerSheet> createState() =>
      _InstalledAppPickerSheetState();
}

class _InstalledAppPickerSheetState
    extends ConsumerState<_InstalledAppPickerSheet> {
  var _query = SearchQuery('');
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    if (ref.read(packagesProvider).isEmpty) {
      _loading = true;
      unawaited(_loadPackages());
    }
  }

  Future<void> _loadPackages() async {
    try {
      await ref.read(systemActionProvider.notifier).getPackages();
    } catch (_) {}
    if (mounted) {
      setState(() {
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final appLocalizations = context.appLocalizations;
    final packages = ref
        .watch(packagesProvider)
        .whereMatches(_query, (pkg) => [pkg.label, pkg.packageName])
        .toList();
    return Scaffold(
      title: appLocalizations.selectFromInstalledApps,
      searchState: AppBarSearchState(
        onSearch: (value) {
          setState(() {
            _query = SearchQuery(value);
          });
        },
      ),
      body: NullStatusSwitcher(
        isLoading: _loading,
        isEmpty: packages.isEmpty,
        isSearching: _query.isNotEmpty,
        nullStatus: NullStatus(
          label: appLocalizations.noData,
          illustration: NullStatusIllustration.apps,
        ),
        child: Builder(
          builder: (context) => PrismListView(
            padding: EdgeInsets.only(
              top: context.contentTopPadding,
              bottom: context.bottomInset,
            ),
            itemExtent: 72,
            itemCount: packages.length,
            itemBuilder: (_, index) {
              final package = packages[index];
              return ListItem(
                leading: PackageIcon(
                  packageName: package.packageName,
                  size: 44,
                ),
                title: Text(
                  package.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  package.packageName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                onTap: () => Navigator.of(context).pop(package),
              );
            },
          ),
        ),
      ),
    );
  }
}

class _RecentAppPickerSheet extends StatefulWidget {
  const _RecentAppPickerSheet({required this.apps});

  final List<_RecentApp> apps;

  @override
  State<_RecentAppPickerSheet> createState() => _RecentAppPickerSheetState();
}

class _RecentAppPickerSheetState extends State<_RecentAppPickerSheet> {
  var _query = SearchQuery('');

  @override
  Widget build(BuildContext context) {
    final appLocalizations = context.appLocalizations;
    final apps = widget.apps
        .whereMatches(_query, (app) => [app.label, app.process, app.processPath])
        .toList();
    return Scaffold(
      title: appLocalizations.selectFromRecentApps,
      searchState: AppBarSearchState(
        onSearch: (value) {
          setState(() {
            _query = SearchQuery(value);
          });
        },
      ),
      body: NullStatusSwitcher(
        isEmpty: apps.isEmpty,
        isSearching: _query.isNotEmpty,
        nullStatus: NullStatus(
          label: appLocalizations.noData,
          illustration: NullStatusIllustration.apps,
        ),
        child: Builder(
          builder: (context) => PrismListView(
            padding: EdgeInsets.only(
              top: context.contentTopPadding,
              bottom: context.bottomInset,
            ),
            itemExtent: 72,
            itemCount: apps.length,
            itemBuilder: (_, index) {
              final app = apps[index];
              final iconId = app.processPath.isNotEmpty
                  ? app.processPath
                  : app.process;
              return ListItem(
                leading: PackageIcon(packageName: iconId, size: 44),
                title: Text(
                  app.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: app.processPath.isNotEmpty
                    ? Text(
                        app.processPath,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      )
                    : null,
                onTap: () => Navigator.of(context).pop(app),
              );
            },
          ),
        ),
      ),
    );
  }
}
