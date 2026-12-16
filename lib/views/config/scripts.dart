import 'dart:async';
import 'dart:convert';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/pages/editor.dart';
import 'package:fl_clash/providers/action.dart';
import 'package:fl_clash/providers/app.dart';
import 'package:fl_clash/providers/database.dart';
import 'package:fl_clash/state.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

class ScriptsView extends ConsumerStatefulWidget {
  const ScriptsView({super.key});

  @override
  ConsumerState<ScriptsView> createState() => _ScriptsViewState();
}

class _ScriptsViewState extends ConsumerState<ScriptsView> {
  late final _scriptsAction = ref.read(scriptsActionProvider.notifier);

  Future<void> _handleDelete(Script script) async {
    final appLocalizations = context.appLocalizations;
    final res = await dialogs.showMessage(
      title: appLocalizations.tip,
      message: TextSpan(
        text: appLocalizations.deleteTip(appLocalizations.script),
      ),
      destructive: true,
      confirmText: appLocalizations.delete,
    );
    if (res != true || !mounted) {
      return;
    }
    await globalState.safeRun(() => _scriptsAction.deleteScript(script.id));
  }

  Widget _buildContent(List<Script> scripts, {required bool isLoading}) {
    final appLocalizations = context.appLocalizations;
    return NullStatusSwitcher(
      isLoading: isLoading,
      isEmpty: scripts.isEmpty,
      nullStatus: NullStatus(
        illustration: NullStatusIllustration.scripts,
        label: appLocalizations.nullTip(appLocalizations.script),
      ),
      child: PrismReorderableListView(
        padding: context.listInsets
            .page(top: 16, bottom: 16)
            .copyWith(
              top: context.contentTopPadding,
              bottom: 16 + context.bottomInset,
            ),
        itemCount: scripts.length,
        itemBuilder: (_, index) => _buildItem(scripts, index),
        proxyDecorator: (_, index, animation) {
          return commonProxyDecorator(
            _buildItem(scripts, index),
            index,
            animation,
          );
        },
        onReorderItem: ref.read(scriptsProvider.notifier).order,
      ),
    );
  }

  List<PopupMenuItem> _buildMenuItems(Script script) {
    final appLocalizations = context.appLocalizations;
    return [
      PopupMenuItem(
        glyph: AppGlyphs.edit,
        label: appLocalizations.edit,
        onPressed: () => _handleToEditor(script),
      ),
      PopupMenuItem(
        glyph: AppGlyphs.profiles,
        label: appLocalizations.scriptBatchApply,
        onPressed: () => _handleBatchApply(script),
      ),
      if (script.url != null) ...[
        PopupMenuItem(
          glyph: AppGlyphs.link,
          label: appLocalizations.url,
          onPressed: () => _handleEditUrl(script),
        ),
        PopupMenuItem(
          glyph: AppGlyphs.sync,
          label: appLocalizations.sync,
          onPressed: () => _handleUpdate(script),
        ),
      ],
      PopupMenuItem(
        danger: true,
        glyph: AppGlyphs.delete,
        label: appLocalizations.delete,
        onPressed: () => _handleDelete(script),
      ),
    ];
  }

  void _handleBatchApply(Script script) {
    showNestedSheet<void>(
      context,
      builder: (_) => _BatchApplyScriptSheet(script: script),
    );
  }

  Widget _buildItem(List<Script> scripts, int index) {
    final script = scripts[index];
    final l10n = context.appLocalizations;
    final appliedCount = ref.watch(
      profilesProvider.select(
        (profiles) => profiles
            .where(
              (profile) =>
                  profile.type != ProfileType.custom &&
                  profile.scriptId == script.id,
            )
            .length,
      ),
    );
    final sourceLabel = script.url != null ? l10n.remote : l10n.local;
    final subtitleText = appliedCount > 0
        ? '$sourceLabel · ${l10n.scriptAppliedProfilesCount(appliedCount)}'
        : sourceLabel;
    return SortableItem(
      key: ValueKey(script.id),
      index: index,
      child: Consumer(
        builder: (_, ref, child) => ContextMenuRegion(
          menuItems: ref.watch(isUpdatingProvider(script.updatingKey))
              ? null
              : _buildMenuItems(script),
          child: child!,
        ),
        child: ItemPositionProvider(
          position: ItemPosition.get(index, scripts.length),
          child: DecorationListItem(
            contentPadding: EdgeInsetsDirectional.only(
              start: context.listInsets.leading,
            ),
            title: Text(
              script.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Text(
              subtitleText,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: context.listCaptionStyle,
            ),
            trailing: _ScriptTrailing(
              script: script,
              onBatchApply: () => _handleBatchApply(script),
            ),
            onPressed: () {
              _handleToEditor(script);
            },
          ),
        ),
      ),
    );
  }

  Future<void> _handleEditUrl(Script script) async {
    final url = await dialogs.showUrlInput(
      title: context.appLocalizations.url,
      value: script.url ?? '',
    );
    if (url == null || url == script.url || !mounted) return;
    final saved = await globalState.safeRun(
      () => _scriptsAction.changeUrl(script, url),
      title: script.label,
    );
    if (saved == false && mounted) {
      dialogs.showBanner(context.appLocalizations.updateFailed);
    }
  }

  Future<void> _handleUpdate(Script script) async {
    await globalState.safeRun(
      () => _scriptsAction.updateScript(script),
      title: script.label,
    );
  }

  List<Script> get _scripts => ref.read(scriptsProvider).value ?? [];

  String? _validateName(String? value, {Script? script}) {
    final appLocalizations = context.appLocalizations;
    final label = value?.trim() ?? '';
    if (label.isEmpty) {
      return appLocalizations.emptyTip(appLocalizations.name);
    }
    if (_scripts.hasLabel(label, except: script)) {
      return appLocalizations.existsTip(appLocalizations.name);
    }
    return null;
  }

  Future<String?> _showNameDialog({Script? script}) async {
    final appLocalizations = context.appLocalizations;
    final res = await dialogs.showCommonDialog<String>(
      child: InputDialog(
        title: appLocalizations.save,
        value: '',
        hintText: appLocalizations.pleaseEnterScriptName,
        inputFormatters: TextInputLimits.limit(TextInputLimits.name),
        validator: (value) => _validateName(value, script: script),
      ),
    );
    return res?.trim().value;
  }

  Future<EditorSaved?> _handleEditorSave(
    String title,
    EditorContent content, {
    Script? script,
  }) async {
    var label = title.trim();
    if (label.isEmpty) {
      final res = await _showNameDialog(script: script);
      if (res == null) {
        return null;
      }
      label = res;
    }
    if (!mounted) return null;
    if (_validateName(label, script: script) case final error?) {
      unawaited(dialogs.showAlert(message: TextSpan(text: error)));
      return null;
    }
    final saved = await globalState.safeRun(
      () async =>
          _scriptsAction.save(label, await content.readText(), id: script?.id),
    );
    return saved == true ? const EditorSaved() : null;
  }

  void _handleToEditor([Script? script]) {
    unawaited(
      BaseNavigator.push(
        context,
        EditorPage(
          titleEditable: true,
          title: script?.label ?? '',
          onSave: (title, content) =>
              _handleEditorSave(title, content, script: script),
          language: Language.javaScript,
          load: () async => script == null
              ? CodeForgeDocument.fromText(scriptTemplate)
              : openEditorFile(await script.path, ifMissing: scriptTemplate),
        ),
      ),
    );
  }

  Future<void> _handleImport(
    String content, {
    String? url,
    required String fileName,
  }) async {
    final label = _scripts.uniqueLabel(
      fileName.fileStem,
      fallback: context.appLocalizations.script,
    );
    await globalState.safeRun(
      () => _scriptsAction.save(label, content, url: url),
    );
  }

  Future<void> _handleImportFromUrl() async {
    final appLocalizations = context.appLocalizations;
    final url = await dialogs.showUrlInput(title: appLocalizations.importUrl);
    if (url == null) {
      return;
    }
    final res = await globalState.loadingRun(
      () => request.getTextResponseForUrl(url),
      title: appLocalizations.importUrl,
      tag: LoadingTag.scripts,
    );
    if (res == null || !mounted) {
      return;
    }
    await _handleImport(res.data ?? '', url: url, fileName: url.urlFileName);
  }

  Future<void> _handleImportFromFile() async {
    final file = await globalState.safeRun(picker.pickerFile);
    if (file == null) {
      return;
    }
    final content = await globalState.safeRun(
      () async => utf8.decode(await file.readBytes()),
    );
    if (content != null && mounted) {
      await _handleImport(content, fileName: file.name);
    }
  }

  @override
  Widget build(BuildContext context) {
    final appLocalizations = context.appLocalizations;
    final scriptsState = ref.watch(scriptsProvider);
    final scripts = scriptsState.value ?? [];
    final isLoading = ref.watch(loadingProvider(LoadingTag.scripts));
    return Scaffold(
      canSort: scripts.length > 1,
      isLoading: isLoading,
      actions: [
        PopupAnchor(
          targetBuilder: (open) {
            return IconButton(
              tooltip: appLocalizations.add,
              onPressed: open,
              icon: const GlyphIcon(AppGlyphs.addCircle),
            );
          },
          popupBuilder: (_) => PopupMenu(
            items: [
              PopupMenuItem(
                glyph: AppGlyphs.compose,
                label: appLocalizations.startFromScratch,
                onPressed: _handleToEditor,
              ),
              PopupMenuItem(
                glyph: AppGlyphs.cloudDownload,
                label: appLocalizations.importUrl,
                onPressed: _handleImportFromUrl,
              ),
              PopupMenuItem(
                glyph: AppGlyphs.importFile,
                label: appLocalizations.importFile,
                onPressed: _handleImportFromFile,
              ),
            ],
          ),
        ),
      ],
      body: _buildContent(scripts, isLoading: scriptsState.isLoading),
      title: appLocalizations.script,
    );
  }
}

class _ScriptTrailing extends ConsumerWidget {
  const _ScriptTrailing({required this.script, required this.onBatchApply});

  final Script script;
  final VoidCallback onBatchApply;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isUpdating = ref.watch(isUpdatingProvider(script.updatingKey));
    // Inset here, not in the row, so the sort handle that replaces it sits flush.
    return Padding(
      padding: EdgeInsetsDirectional.only(end: context.listInsets.trailing),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 4,
        children: [
          AnimatedSwitcher(
            duration: context.motionDuration(commonDuration),
            layoutBuilder: (current, previous) => Stack(
              alignment: AlignmentDirectional.centerEnd,
              children: [...previous, ?current],
            ),
            child: isUpdating
                ? const ActivityIndicator(key: ValueKey('loading'), size: 24)
                : LastUpdateTimeText(
                    key: const ValueKey('time'),
                    lastUpdateDate: script.lastUpdateTime,
                    compact: true,
                    style: context.listCaptionStyle,
                  ),
          ),
          IconButton(
            tooltip: context.appLocalizations.scriptBatchApply,
            onPressed: isUpdating ? null : onBatchApply,
            icon: const GlyphIcon(AppGlyphs.profiles, size: 18),
          ),
        ],
      ),
    );
  }
}

class _BatchApplyScriptSheet extends ConsumerStatefulWidget {
  const _BatchApplyScriptSheet({required this.script});

  final Script script;

  @override
  ConsumerState<_BatchApplyScriptSheet> createState() =>
      _BatchApplyScriptSheetState();
}

class _BatchApplyScriptSheetState
    extends ConsumerState<_BatchApplyScriptSheet> {
  late Set<int> _selectedIds;

  @override
  void initState() {
    super.initState();
    final profiles = ref.read(profilesProvider);
    _selectedIds = {
      for (final profile in profiles)
        if (profile.type != ProfileType.custom &&
            profile.scriptId == widget.script.id)
          profile.id,
    };
  }

  String _profileTypeLabel(BuildContext context, ProfileType type) {
    final l10n = context.appLocalizations;
    return switch (type) {
      ProfileType.url => l10n.remote,
      ProfileType.file => l10n.local,
      ProfileType.bundle => l10n.merged,
      ProfileType.custom => l10n.custom,
    };
  }

  void _toggle(int profileId, bool selected) {
    setState(() {
      if (selected) {
        _selectedIds.add(profileId);
      } else {
        _selectedIds.remove(profileId);
      }
    });
  }

  void _handleSave() {
    ref
        .read(scriptsActionProvider.notifier)
        .applyToProfiles(widget.script.id, _selectedIds);
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.appLocalizations;
    final scripts = ref.watch(scriptsProvider).value ?? const <Script>[];
    final scriptLabels = {
      for (final item in scripts) item.id: item.label,
    };
    final profiles = [
      for (final profile in ref.watch(profilesProvider))
        if (profile.type != ProfileType.custom) profile,
    ];
    final eligibleIds = {for (final profile in profiles) profile.id};
    final selectedCount = _selectedIds.intersection(eligibleIds).length;
    final allSelected =
        profiles.isNotEmpty && selectedCount == profiles.length;

    return Scaffold(
      title: '${l10n.scriptBatchApply} · ${widget.script.label}',
      confirmationAction: IconButtonData(
        glyph: AppGlyphs.check,
        tooltip: l10n.save,
        onPressed: profiles.isEmpty ? null : _handleSave,
      ),
      body: NullStatusSwitcher(
        isEmpty: profiles.isEmpty,
        nullStatus: NullStatus(
          illustration: NullStatusIllustration.profile,
          label: l10n.nullTip(l10n.profiles),
        ),
        child: Builder(
          builder: (context) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(height: context.contentTopPadding),
              Padding(
                padding: context.listInsets.page(bottom: 10),
                child: Row(
                  spacing: 8,
                  children: [
                    Expanded(
                      child: Text(
                        '${l10n.scriptAppliedProfilesCount(selectedCount)} / ${profiles.length}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTextStyle.footnote
                            .of(context)
                            .copyWith(
                              color: context.colorScheme.onSurfaceVariant,
                            ),
                      ),
                    ),
                    TonalButton(
                      size: TonalButtonSize.compact,
                      label: l10n.selectAll,
                      onPressed: allSelected
                          ? null
                          : () => setState(() => _selectedIds = {...eligibleIds}),
                    ),
                    TonalButton(
                      size: TonalButtonSize.compact,
                      label: l10n.cancelSelectAll,
                      onPressed: selectedCount == 0
                          ? null
                          : () => setState(() => _selectedIds.clear()),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: ListView.builder(
                  padding: context.listInsets.page(
                    bottom: 32 + context.bottomInset,
                  ),
                  itemCount: profiles.length,
                  itemBuilder: (context, index) {
                    final profile = profiles[index];
                    final selected = _selectedIds.contains(profile.id);
                    final otherScriptName =
                        profile.scriptId != null &&
                            profile.scriptId != widget.script.id
                        ? scriptLabels[profile.scriptId]
                        : null;
                    final subtitle = otherScriptName != null
                        ? l10n.scriptCurrentScript(otherScriptName)
                        : _profileTypeLabel(context, profile.type);
                    return ItemPositionProvider(
                      position: ItemPosition.get(index, profiles.length),
                      child: DecorationListItem(
                        key: ValueKey(profile.id),
                        title: EmojiText(
                          profile.realLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: context.listCaptionStyle,
                        ),
                        trailing: Checkbox(
                          value: selected,
                          onChanged: (value) =>
                              _toggle(profile.id, value ?? false),
                        ),
                        onPressed: () => _toggle(profile.id, !selected),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
