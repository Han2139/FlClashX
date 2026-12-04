import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/common/window.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/features/form/form.dart';
import 'package:fl_clash/l10n/l10n.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:rust_api/window.dart';

String _startupSizeLabel(AppLocalizations l10n, WindowStartupSize mode) =>
    switch (mode) {
      WindowStartupSize.remember => l10n.startupWindowSizeRemember,
      WindowStartupSize.defaultSize => l10n.startupWindowSizeDefault,
      WindowStartupSize.compact => l10n.startupWindowSizeCompact,
      WindowStartupSize.large => l10n.startupWindowSizeLarge,
      WindowStartupSize.custom => l10n.startupWindowSizeCustom,
      WindowStartupSize.maximized => l10n.startupWindowSizeMaximized,
    };

class StartupWindowView extends ConsumerWidget {
  const StartupWindowView({super.key});

  Future<void> _showCustomSizeForm(BuildContext context) async {
    await showFormSheet<void>(
      context: context,
      builder: (_) => const _StartupWindowSizeForm(),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.appLocalizations;
    final setting = ref.watch(
      appSettingProvider.select(
        (state) => (
          size: state.windowStartupSize,
          width: state.windowStartupWidth,
          height: state.windowStartupHeight,
          rememberPosition: state.rememberWindowPosition,
          rememberMaximized: state.rememberWindowMaximized,
        ),
      ),
    );
    final isMaximizedMode = setting.size == WindowStartupSize.maximized;
    final isRememberMode = setting.size == WindowStartupSize.remember;
    return BaseScaffold(
      title: l10n.startupWindow,
      body: ListView(
        padding: context.listInsets.page().copyWith(
          top: context.sectionsTopPadding,
          bottom: 16 + context.bottomInset,
        ),
        children: [
          generateSection(
            items: [
              ListItem<WindowStartupSize>.options(
                title: Text(l10n.startupWindowSize),
                options: WindowStartupSize.values,
                value: setting.size,
                textBuilder: (value) => _startupSizeLabel(l10n, value),
                onChanged: (value) {
                  ref
                      .read(appSettingProvider.notifier)
                      .update((state) => state.copyWith(windowStartupSize: value));
                },
              ),
              if (setting.size == WindowStartupSize.custom)
                ListItem(
                  title: Text(l10n.startupWindowCustomSize),
                  subtitle: Text('${setting.width} × ${setting.height}'),
                  onTap: () => _showCustomSizeForm(context),
                ),
            ],
            last: isMaximizedMode,
          ),
          if (!isMaximizedMode)
            generateSection(
              items: [
                ListItem.toggle(
                  title: Text(l10n.rememberWindowPosition),
                  value: setting.rememberPosition,
                  onChanged: (value) {
                    ref
                        .read(appSettingProvider.notifier)
                        .update(
                          (state) =>
                              state.copyWith(rememberWindowPosition: value),
                        );
                  },
                ),
                if (isRememberMode)
                  ListItem.toggle(
                    title: Text(l10n.rememberWindowMaximized),
                    value: setting.rememberMaximized,
                    onChanged: (value) {
                      ref
                          .read(appSettingProvider.notifier)
                          .update(
                            (state) =>
                                state.copyWith(rememberWindowMaximized: value),
                          );
                    },
                  ),
              ],
              last: true,
            ),
        ],
      ),
    );
  }
}

class _StartupWindowSizeForm extends ConsumerStatefulWidget {
  const _StartupWindowSizeForm();

  @override
  ConsumerState<_StartupWindowSizeForm> createState() =>
      _StartupWindowSizeFormState();
}

class _StartupWindowSizeFormState
    extends ConsumerState<_StartupWindowSizeForm> {
  late final TextEditingController _widthController;
  late final TextEditingController _heightController;

  @override
  void initState() {
    super.initState();
    final setting = ref.read(appSettingProvider);
    _widthController = TextEditingController(
      text: setting.windowStartupWidth.toString(),
    );
    _heightController = TextEditingController(
      text: setting.windowStartupHeight.toString(),
    );
  }

  @override
  void dispose() {
    _widthController.dispose();
    _heightController.dispose();
    super.dispose();
  }

  String? _validateDimension(
    String value,
    String label,
    int min,
    int max,
    AppLocalizations l10n,
  ) {
    if (value.isEmpty) {
      return l10n.emptyTip(label);
    }
    final parsed = int.tryParse(value);
    if (parsed == null) {
      return l10n.numberTip(label);
    }
    if (parsed < min || parsed > max) {
      return l10n.startupWindowSizeRangeTip(label, min, max);
    }
    return null;
  }

  Future<void> _useCurrentSize() async {
    try {
      final bounds = await desktopWindow.getBounds();
      if (!mounted || bounds.width <= 0 || bounds.height <= 0) {
        return;
      }
      final width = bounds.width.round().clamp(
        minStartupWindowWidth,
        maxStartupWindowWidth,
      );
      final height = bounds.height.round().clamp(
        minStartupWindowHeight,
        maxStartupWindowHeight,
      );
      setState(() {
        _widthController.text = '$width';
        _heightController.text = '$height';
      });
    } catch (_) {}
  }

  void _handleSave() {
    final l10n = context.appLocalizations;
    final widthError = _validateDimension(
      _widthController.text,
      l10n.startupWindowWidth,
      minStartupWindowWidth,
      maxStartupWindowWidth,
      l10n,
    );
    final heightError = _validateDimension(
      _heightController.text,
      l10n.startupWindowHeight,
      minStartupWindowHeight,
      maxStartupWindowHeight,
      l10n,
    );
    if (widthError != null || heightError != null) {
      return;
    }
    ref
        .read(appSettingProvider.notifier)
        .update(
          (state) => state.copyWith(
            windowStartupWidth: int.parse(_widthController.text),
            windowStartupHeight: int.parse(_heightController.text),
          ),
        );
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.appLocalizations;
    final widthError = _validateDimension(
      _widthController.text,
      l10n.startupWindowWidth,
      minStartupWindowWidth,
      maxStartupWindowWidth,
      l10n,
    );
    final heightError = _validateDimension(
      _heightController.text,
      l10n.startupWindowHeight,
      minStartupWindowHeight,
      maxStartupWindowHeight,
      l10n,
    );
    return FormPage(
      title: l10n.startupWindowCustomSize,
      onSave: _handleSave,
      error: widthError ?? heightError,
      children: [
        generateSection(
          items: [
            FormRow(
              title: l10n.startupWindowWidth,
              invalid: widthError != null,
              trailing: FormRowTextField(
                controller: _widthController,
                hintText: '$minStartupWindowWidth–$maxStartupWindowWidth',
                keyboardType: TextInputType.number,
                textInputAction: TextInputAction.next,
                inputFormatters: TextInputLimits.digitsOnly(4),
                onChanged: (_) => setState(() {}),
                onFieldSubmitted: (_) => _handleSave(),
              ),
            ),
            FormRow(
              title: l10n.startupWindowHeight,
              invalid: heightError != null,
              trailing: FormRowTextField(
                controller: _heightController,
                hintText: '$minStartupWindowHeight–$maxStartupWindowHeight',
                keyboardType: TextInputType.number,
                textInputAction: TextInputAction.done,
                inputFormatters: TextInputLimits.digitsOnly(4),
                onChanged: (_) => setState(() {}),
                onFieldSubmitted: (_) => _handleSave(),
              ),
            ),
          ],
        ),
        generateSection(
          items: [
            FormRow(
              title: l10n.startupWindowUseCurrentSize,
              onPressed: _useCurrentSize,
            ),
          ],
        ),
      ],
    );
  }
}
