import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pinyin/pinyin.dart';
import '../../../../data/models/novelai_models.dart';
import '../../../../data/services/prompt_token_counter_service.dart';
import '../../../../l10n/app_localizations.dart';
import '../../../core/context_l10n.dart';
import '../../../core/theme/theme_context_extensions.dart';
import '../../../../data/services/wd14_online_service.dart';
import '../../../../data/models/style_preset.dart';
import 'img2img_section.dart';
import 'precise_reference_section.dart';
import '../../../core/widgets/app_collapsible_section.dart';
import '../../../core/widgets/app_icon_button.dart';
import '../../../core/widgets/app_segmented_controls.dart';
import '../../../core/widgets/app_transitions.dart';
import '../view_models/studio_view_model.dart';
import 'fixed_affixes_panel.dart';
import 'prompt_editor_card.dart';
import 'prompt_extension_deck.dart';
import 'prompt_panel_shared.dart';
import 'rich_prompt_text_controller.dart';
import 'studio_shared.dart';

/// 侧边栏页面二：提示词管理
/// 支持官方双模式：垂直堆叠模式与标签页切换模式，共用同一套编辑卡。
class PromptsPage extends StatefulWidget {
  final StudioViewModel viewModel;

  const PromptsPage({super.key, required this.viewModel});

  @override
  State<PromptsPage> createState() => _PromptsPageState();
}

class _PromptsPageState extends State<PromptsPage> {
  static final Listenable _emptyListenable = Listenable.merge(const []);
  static const int _debounceLengthThreshold = 160;
  static const Duration _tokenDebounceDelay = Duration(milliseconds: 150);
  late Listenable _pageListenable;
  Timer? _positiveTokenDebounceTimer;
  Timer? _negativeTokenDebounceTimer;
  PromptTokenUsage? _cachedPositiveUsage;
  PromptTokenUsage? _cachedNegativeUsage;
  String? _cachedPositiveKey;
  String? _cachedNegativeKey;
  DateTime? _lastPositiveCountAt;
  DateTime? _lastNegativeCountAt;
  late final RichPromptTextController _promptController;
  late final RichPromptTextController _negativeController;
  late final RichPromptTextController _prefixController;
  late final RichPromptTextController _suffixController;

  bool _isTabbedMode = false;
  int _activeTab = 0; // 0: Prompt, 1: Undesired Content

  @override
  void initState() {
    super.initState();
    _pageListenable = Listenable.merge([
      widget.viewModel,
      PromptTokenCounterService.instance.readyRevision,
    ]);
    final params = widget.viewModel.params;
    _isTabbedMode = widget.viewModel.promptTabbedMode;
    _activeTab = widget.viewModel.promptActiveTab;
    _promptController = RichPromptTextController(text: params.prompt);
    _prefixController = RichPromptTextController(
      text: params.prefixPrompt ?? '',
    );
    _suffixController = RichPromptTextController(
      text: params.suffixPrompt ?? '',
    );
    _negativeController = RichPromptTextController(text: params.negativePrompt);
  }

  @override
  void didUpdateWidget(covariant PromptsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.viewModel != widget.viewModel) {
      _pageListenable = Listenable.merge([
      widget.viewModel,
      PromptTokenCounterService.instance.readyRevision,
    ]);
    }
    _syncFromViewModel();
  }

  void _syncFromViewModel() {
    final params = widget.viewModel.params;
    if (_isTabbedMode != widget.viewModel.promptTabbedMode) {
      _isTabbedMode = widget.viewModel.promptTabbedMode;
    }
    if (_activeTab != widget.viewModel.promptActiveTab) {
      _activeTab = widget.viewModel.promptActiveTab;
    }
    if (_promptController.text != params.prompt) {
      _promptController.text = params.prompt;
    }
    if (_prefixController.text != (params.prefixPrompt ?? '')) {
      _prefixController.text = params.prefixPrompt ?? '';
    }
    if (_suffixController.text != (params.suffixPrompt ?? '')) {
      _suffixController.text = params.suffixPrompt ?? '';
    }
    if (_negativeController.text != params.negativePrompt) {
      _negativeController.text = params.negativePrompt;
    }
  }

  @override
  void dispose() {
    _positiveTokenDebounceTimer?.cancel();
    _negativeTokenDebounceTimer?.cancel();
    _promptController.dispose();
    _negativeController.dispose();
    _prefixController.dispose();
    _suffixController.dispose();
    super.dispose();
  }

  PromptTokenUsage? _resolvePositiveTokenUsage(NaiGenerationParams params) {
    if (viewModelIsComfyUi) return null;
    final readyRevision =
        PromptTokenCounterService.instance.readyRevision.value;
    final key =
        '${params.model}\x00$readyRevision\x00${params.prompt}\x00'
        '${params.prefixPrompt ?? ''}\x00${params.suffixPrompt ?? ''}\x00'
        '${params.qualityToggle}';
    if (_cachedPositiveUsage != null && _cachedPositiveKey == key) {
      return _cachedPositiveUsage;
    }
    final now = DateTime.now();
    final shouldDebounce =
        _cachedPositiveUsage != null &&
        key.length > _debounceLengthThreshold &&
        _lastPositiveCountAt != null &&
        now.difference(_lastPositiveCountAt!) < _tokenDebounceDelay;
    if (shouldDebounce) {
      _positiveTokenDebounceTimer?.cancel();
      _positiveTokenDebounceTimer = Timer(_tokenDebounceDelay, () {
        if (!mounted) return;
        setState(() => _lastPositiveCountAt = null);
      });
      return _cachedPositiveUsage;
    }
    _positiveTokenDebounceTimer?.cancel();
    final usage = PromptTokenCounterService.instance.countPositive(params);
    _cachedPositiveUsage = usage;
    _cachedPositiveKey = key;
    _lastPositiveCountAt = now;
    return usage;
  }

  PromptTokenUsage? _resolveNegativeTokenUsage(NaiGenerationParams params) {
    if (viewModelIsComfyUi) return null;
    final readyRevision =
        PromptTokenCounterService.instance.readyRevision.value;
    final key =
        '${params.model}\x00$readyRevision\x00${params.negativePrompt}';
    if (_cachedNegativeUsage != null && _cachedNegativeKey == key) {
      return _cachedNegativeUsage;
    }
    final now = DateTime.now();
    final shouldDebounce =
        _cachedNegativeUsage != null &&
        key.length > _debounceLengthThreshold &&
        _lastNegativeCountAt != null &&
        now.difference(_lastNegativeCountAt!) < _tokenDebounceDelay;
    if (shouldDebounce) {
      _negativeTokenDebounceTimer?.cancel();
      _negativeTokenDebounceTimer = Timer(_tokenDebounceDelay, () {
        if (!mounted) return;
        setState(() => _lastNegativeCountAt = null);
      });
      return _cachedNegativeUsage;
    }
    _negativeTokenDebounceTimer?.cancel();
    final usage = PromptTokenCounterService.instance.countNegative(params);
    _cachedNegativeUsage = usage;
    _cachedNegativeKey = key;
    _lastNegativeCountAt = now;
    return usage;
  }

  void _updatePrompt(String value) {
    widget.viewModel.updateParams(
      widget.viewModel.params.copyWith(prompt: value),
    );
  }

  void _updateNegative(String value) {
    widget.viewModel.updateParams(
      widget.viewModel.params.copyWith(negativePrompt: value),
    );
  }

  // --- 只读灰色标签与工具条组装 (堆叠 / 标签页两种模式共用) ---

  /// 当前是否处于 ComfyUI 模式 (质量词/UC 预设与 Token 上限不生效)
  bool get viewModelIsComfyUi => widget.viewModel.isComfyUiMode;

  List<GrayTag> _promptHeaderTags(NaiGenerationParams params) {
    final hasPrefix =
        params.applyFixedPrompts &&
        (params.prefixPrompt?.trim().isNotEmpty ?? false);
    return [
      if (hasPrefix)
        GrayTag(context.l10n.promptsPrefixBadge, params.prefixPrompt!.trim()),
    ];
  }

  List<GrayTag> _promptFooterTags(NaiGenerationParams params) {
    final hasSuffix =
        params.applyFixedPrompts &&
        (params.suffixPrompt?.trim().isNotEmpty ?? false);
    final qualityTags = viewModelIsComfyUi
        ? ''
        : NovelAiQualityTagsHelper.getQualityTags(
            params.model,
            resolveQualityPreset(params),
          );
    return [
      if (hasSuffix)
        GrayTag(context.l10n.promptsSuffixBadge, params.suffixPrompt!.trim()),
      if (qualityTags.isNotEmpty)
        GrayTag(context.l10n.promptsQualityTags, qualityTags),
      // 透明背景为 NovelAI 专属标签，ComfyUI 模式不拼接也不展示
      if (params.transparentBg && !viewModelIsComfyUi)
        GrayTag(
          context.l10n.promptsTransparentBackground,
          'transparent background',
        ),
    ];
  }

  List<GrayTag> _negativeFooterTags(NaiGenerationParams params) {
    if (viewModelIsComfyUi || params.isMediumEffort) return const [];
    final ucPresetStr = NovelAiUndesiredContentHelper.getUndesiredContent(
      params.model,
      params.ucPresetKey,
    );
    return [
      if (ucPresetStr.isNotEmpty)
        GrayTag(
          '${context.l10n.promptsUcPreset}: ${promptPresetLabel(context, params.ucPresetKey)}',
          ucPresetStr,
        ),
    ];
  }

  Widget? _promptToolbar() => buildPositivePromptToolbar(
    context,
    widget.viewModel,
    _promptController,
  );

  Widget? _negativeToolbar() =>
      buildNegativePromptToolbar(context, widget.viewModel);

  // --- 布局 ---

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      // 保活隐藏页暂停订阅；切回提示词页时自动读取最新参数。
      listenable: TickerMode.valuesOf(context).enabled
          ? _pageListenable
          : _emptyListenable,
      builder: (context, _) {
        final l10n = context.l10n;
        final viewModel = widget.viewModel;
        _syncFromViewModel();

        // 同步设置项：标签分类着色开关 (设置弹窗保存后 viewModel 通知重建)
        final showCategoryColors = viewModel.config.showTagCategoryColors;
        for (final c in [
          _promptController,
          _negativeController,
          _prefixController,
          _suffixController,
        ]) {
          c.setHighlightOptions(categoryColors: showCategoryColors);
        }

        final hasClearableMain =
            widget.viewModel.params.prompt.trim().isNotEmpty ||
            widget.viewModel.params.negativePrompt.trim().isNotEmpty ||
            widget.viewModel.params.characterPrompts.isNotEmpty;
        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  child: PageHeader(
                    title: l10n.promptsPageTitle,
                    subtitle: l10n.promptsPageSubtitle,
                  ),
                ),
                AppIconButton(
                  key: const ValueKey('prompts_clear_main_and_characters'),
                  icon: Icons.clear_all_rounded,
                  size: 30,
                  iconSize: 16,
                  tooltip: context.l10n.promptsClearMainAndCharacters,
                  variant: AppIconButtonVariant.ghost,
                  onPressed: hasClearableMain
                      ? () {
                          _promptController.clear();
                          _negativeController.clear();
                          widget.viewModel.clearMainPromptAndCharacters();
                        }
                      : null,
                ),
                const SizedBox(width: 4),
                // 本地 fork：WD14 在线反推快捷入口
                TextButton.icon(
                  onPressed: () => showDialog<void>(
                    context: context,
                    builder: (dialogContext) => AlertDialog(
                      title: Text(context.l10n.wd14Title),
                      content: SizedBox(
                        width: 480,
                        child: _Wd14QuickCard(viewModel: viewModel),
                      ),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.of(dialogContext).pop(),
                          child: Text(dialogContext.l10n.commonClose),
                        ),
                      ],
                    ),
                  ),
                  icon: const Icon(Icons.sell_outlined, size: 16),
                  label: Text(context.l10n.wd14Title),
                ),
              ],
            ),
            const SizedBox(height: 16),
            if (_isTabbedMode)
              _buildTabbedSection(l10n)
            else
              _buildStackedSection(l10n),

            // 提示词扩展甲板：多角色提示词 → 固定词缀左右滑动切换
            const SizedBox(height: 18),
            PromptExtensionDeck(
              viewModel: viewModel,
              prefixController: _prefixController,
              suffixController: _suffixController,
            ),

            const SizedBox(height: 18),
            AppCollapsibleSection(
              title: l10n.promptsImg2imgSection,
              initiallyExpanded: true,
              child: Img2imgSection(viewModel: viewModel),
            ),

            const SizedBox(height: 18),
            AppCollapsibleSection(
              title: l10n.promptsVibeSection,
              initiallyExpanded: true,
              child: VibeTransferSection(viewModel: viewModel),
            ),

            const SizedBox(height: 18),
            AppCollapsibleSection(
              title: l10n.promptsPreciseReference,
              initiallyExpanded: true,
              child: PreciseReferenceSection(viewModel: viewModel),
            ),

            const SizedBox(height: 18),
            // 本地 fork：画风串预设与输出选项 (元数据 / 水印开关)
            _StylePresetCard(viewModel: viewModel),
            const SizedBox(height: 18),
            _OutputOptionsCard(viewModel: viewModel),

            // 排除违禁词：作用于全部提示词的助手读取脱敏，独立置于页尾
            const SizedBox(height: 14),
            BannedWordsCard(viewModel: viewModel),
          ],
        );
      },
    );
  }

  /// 垂直堆叠模式：Prompt 卡与 Undesired Content 卡上下排列
  Widget _buildStackedSection(AppLocalizations l10n) {
    final viewModel = widget.viewModel;
    final params = viewModel.params;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Expanded(child: SectionHeader(l10n.promptsPositiveTitle)),
            if (params.prompt.trim().isNotEmpty)
              ClearTextLink(
                onTap: () {
                  _promptController.clear();
                  _updatePrompt('');
                },
              ),
          ],
        ),
        const SizedBox(height: 8),
        PromptEditorCard(
          controller: _promptController,
          onChanged: _updatePrompt,
          hintText: l10n.promptsCorePromptHint,
          minLines: 4,
          maxLines: 10,
          initialHeight: viewModel.promptHeightStacked,
          onHeightChanged: viewModel.updatePromptHeightStacked,
          headerTags: _promptHeaderTags(params),
          footerTags: _promptFooterTags(params),
          toolbar: _promptToolbar(),
          enableAutocomplete: viewModel.config.enableTagAutocomplete,
          showTranslation: viewModel.config.showTagTranslations,
          tokenUsage: _resolvePositiveTokenUsage(params),
        ),
        _StyleTagsRow(tags: viewModel.activeStylePreset?.positive ?? ''),

        const SizedBox(height: 16),

        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Expanded(child: SectionHeader(l10n.promptsNegativeTitle)),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (!params.isMediumEffort &&
                    params.negativePrompt.trim().isNotEmpty)
                  ClearTextLink(
                    onTap: () {
                      _negativeController.clear();
                      _updateNegative('');
                    },
                  ),
                const SizedBox(width: 6),
                AppIconButton(
                  icon: Icons.splitscreen_rounded,
                  tooltip: l10n.promptsSwitchToTabbedMode,
                  size: 26,
                  iconSize: 15,
                  radius: 6,
                  onPressed: () {
                    setState(() {
                      _isTabbedMode = true;
                      _activeTab = 1;
                    });
                    viewModel.setPromptTabbedMode(true);
                    viewModel.setPromptActiveTab(1);
                  },
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 8),
        PromptEditorCard(
          controller: _negativeController,
          onChanged: _updateNegative,
          readOnly: params.isMediumEffort,
          hintText: params.isMediumEffort
              ? l10n.promptsMediumUcLocked
              : l10n.promptsCustomUndesiredHint,
          minLines: 3,
          maxLines: 8,
          initialHeight: viewModel.negativePromptHeightStacked,
          onHeightChanged: viewModel.updateNegativePromptHeightStacked,
          footerTags: _negativeFooterTags(params),
          toolbar: _negativeToolbar(),
          enableAutocomplete: viewModel.config.enableTagAutocomplete,
          showTranslation: viewModel.config.showTagTranslations,
          tokenUsage: _resolveNegativeTokenUsage(params),
        ),
        _StyleTagsRow(tags: viewModel.activeStylePreset?.negative ?? ''),
      ],
    );
  }


  /// 标签页模式：Prompt 与 Undesired Content 胶囊切换，单卡高空间输入
  Widget _buildTabbedSection(AppLocalizations l10n) {
    final viewModel = widget.viewModel;
    final params = viewModel.params;
    final activeTab = _activeTab == 1 ? 1 : 0;
    final isPromptTab = activeTab == 0;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Flexible(
              child: AppSegmentedCardBar<String>(
                scrollable: true,
                items: [
                  AppSegmentedItem(
                    value: 'prompt',
                    label: l10n.promptsPositiveTitle,
                  ),
                  AppSegmentedItem(
                    value: 'undesired',
                    label: l10n.promptsNegativeTitle,
                  ),
                ],
                selectedValue: isPromptTab ? 'prompt' : 'undesired',
                onValueChanged: (v) {
                  final tab = v == 'prompt' ? 0 : 1;
                  setState(() => _activeTab = tab);
                  viewModel.setPromptActiveTab(tab);
                },
              ),
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if ((isPromptTab && params.prompt.trim().isNotEmpty) ||
                    (!isPromptTab &&
                        !params.isMediumEffort &&
                        params.negativePrompt.trim().isNotEmpty))
                  ClearTextLink(
                    onTap: () {
                      if (isPromptTab) {
                        _promptController.clear();
                        _updatePrompt('');
                      } else {
                        _negativeController.clear();
                        _updateNegative('');
                      }
                    },
                  ),
                const SizedBox(width: 4),
                AppIconButton(
                  icon: Icons.view_agenda_outlined,
                  tooltip: l10n.promptsSwitchToStackedMode,
                  size: 26,
                  iconSize: 15,
                  radius: 6,
                  onPressed: () {
                    setState(() => _isTabbedMode = false);
                    viewModel.setPromptTabbedMode(false);
                  },
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 10),

        AppPageSideBySide(
          index: activeTab,
          enableBlur: false,
          child: isPromptTab
              ? PromptEditorCard(
                  controller: _promptController,
                  onChanged: _updatePrompt,
                  hintText: l10n.promptsTabbedPromptHint,
                  minLines: 8,
                  maxLines: 16,
                  initialHeight: viewModel.promptHeightTabbed,
                  onHeightChanged: viewModel.updatePromptHeightTabbed,
                  headerTags: _promptHeaderTags(params),
                  footerTags: _promptFooterTags(params),
                  toolbar: _promptToolbar(),
                  enableAutocomplete: viewModel.config.enableTagAutocomplete,
                  showTranslation: viewModel.config.showTagTranslations,
                  tokenUsage: _resolvePositiveTokenUsage(params),
                )
              : PromptEditorCard(
                  controller: _negativeController,
                  onChanged: _updateNegative,
                  readOnly: params.isMediumEffort,
                  hintText: params.isMediumEffort
                      ? l10n.promptsMediumUcLocked
                      : l10n.promptsTabbedUndesiredHint,
                  minLines: 8,
                  maxLines: 16,
                  initialHeight: viewModel.negativePromptHeightTabbed,
                  onHeightChanged: viewModel.updateNegativePromptHeightTabbed,
                  footerTags: _negativeFooterTags(params),
                  toolbar: _negativeToolbar(),
                  enableAutocomplete: viewModel.config.enableTagAutocomplete,
                  showTranslation: viewModel.config.showTagTranslations,
                  tokenUsage: _resolveNegativeTokenUsage(params),
                ),
        ),
      ],
    );
  }
}

/// 输出选项：元数据保留开关 + 私有 stripTags。
class _OutputOptionsCard extends StatefulWidget {
  const _OutputOptionsCard({required this.viewModel});

  final StudioViewModel viewModel;

  @override
  State<_OutputOptionsCard> createState() => _OutputOptionsCardState();
}

class _OutputOptionsCardState extends State<_OutputOptionsCard> {
  late final TextEditingController _stripController;
  late final TextEditingController _negativeStripController;
  late final TextEditingController _bannedWordsController;
  late final FocusNode _stripFocusNode;
  late final FocusNode _negativeStripFocusNode;

  @override
  void initState() {
    super.initState();
    _stripController = TextEditingController(
      text: widget.viewModel.params.stripTags,
    );
    _negativeStripController = TextEditingController(
      text: widget.viewModel.params.stripNegativeTags,
    );
    _bannedWordsController = TextEditingController(
      text: widget.viewModel.params.bannedWords,
    );
    // 失焦视为一次输入提交：把当前内容并入历史缓存 (去重 + 最新在前)。
    _stripFocusNode = FocusNode()..addListener(_onStripFocusChanged);
    _negativeStripFocusNode = FocusNode()
      ..addListener(_onNegativeStripFocusChanged);
  }

  void _onStripFocusChanged() {
    if (!_stripFocusNode.hasFocus) _commitStripHistory();
  }

  void _onNegativeStripFocusChanged() {
    if (!_negativeStripFocusNode.hasFocus) _commitNegativeStripHistory();
  }

  void _applyHistoryValue(TextEditingController controller, String value) {
    controller.text = value;
    controller.selection = TextSelection.collapsed(offset: value.length);
  }

  Future<List<String>> _commitStripHistory() async {
    final value = _stripController.text.trim();
    if (value.isEmpty) return widget.viewModel.loadStripTagHistory();
    return widget.viewModel.recordStripTagHistory(value);
  }

  Future<void> _applyStripHistory(String value) async {
    _applyHistoryValue(_stripController, value);
    widget.viewModel.updateParams(
      widget.viewModel.params.copyWith(stripTags: value),
    );
  }

  Future<void> _clearStripHistory() async {
    await widget.viewModel.clearStripTagHistory();
  }

  Future<List<String>> _commitNegativeStripHistory() async {
    final value = _negativeStripController.text.trim();
    if (value.isEmpty) {
      return widget.viewModel.loadStripTagHistory(negative: true);
    }
    return widget.viewModel.recordStripTagHistory(value, negative: true);
  }

  Future<void> _applyNegativeStripHistory(String value) async {
    _applyHistoryValue(_negativeStripController, value);
    widget.viewModel.updateParams(
      widget.viewModel.params.copyWith(stripNegativeTags: value),
    );
  }

  Future<void> _clearNegativeStripHistory() async {
    await widget.viewModel.clearStripTagHistory(negative: true);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final viewModel = widget.viewModel;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionHeader(l10n.promptOutputTitle),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: Text(
                l10n.promptStripAllTitle,
                style: const TextStyle(fontSize: 12),
              ),
            ),
            Checkbox(
              value: viewModel.effectiveStripAll,
              onChanged: (value) => viewModel.setStripAll(value ?? false),
              visualDensity: VisualDensity.compact,
            ),
          ],
        ),
        const SizedBox(height: 4),
        Row(
          children: [
            Expanded(child: SectionHeader(l10n.promptStripTags)),
            _StripTagHistoryButton(
              key: const Key('strip_tags_history_button'),
              onCommit: _commitStripHistory,
              onSelected: _applyStripHistory,
              onClear: _clearStripHistory,
            ),
          ],
        ),
        const SizedBox(height: 6),
        TextField(
          key: const Key('strip_tags_field'),
          controller: _stripController,
          focusNode: _stripFocusNode,
          minLines: 2,
          maxLines: 4,
          style: const TextStyle(fontSize: 12),
          decoration: InputDecoration(
            isDense: true,
            hintText: 'silver hair, blue eyes, 1girl',
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
          ),
          // 桌面端鼠标点击框外默认不失焦；显式失焦以便提交历史。
          onTapOutside: (_) => _stripFocusNode.unfocus(),
          onChanged: (value) => viewModel.updateParams(
            viewModel.params.copyWith(stripTags: value),
          ),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(child: SectionHeader(l10n.promptStripNegativeTags)),
            _StripTagHistoryButton(
              key: const Key('strip_negative_tags_history_button'),
              onCommit: _commitNegativeStripHistory,
              onSelected: _applyNegativeStripHistory,
              onClear: _clearNegativeStripHistory,
            ),
          ],
        ),
        const SizedBox(height: 6),
        TextField(
          key: const Key('strip_negative_tags_field'),
          controller: _negativeStripController,
          focusNode: _negativeStripFocusNode,
          minLines: 2,
          maxLines: 4,
          style: const TextStyle(fontSize: 12),
          decoration: InputDecoration(
            isDense: true,
            hintText: 'lowres, bad anatomy',
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
          ),
          // 桌面端鼠标点击框外默认不失焦；显式失焦以便提交历史。
          onTapOutside: (_) => _negativeStripFocusNode.unfocus(),
          onChanged: (value) => viewModel.updateParams(
            viewModel.params.copyWith(stripNegativeTags: value),
          ),
        ),

        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(l10n.bannedWordsTitle,
                      style: const TextStyle(fontSize: 12)),
                  Text(l10n.bannedWordsSubtitle,
                      style: const TextStyle(fontSize: 10)),
                ],
              ),
            ),
            Switch(
              value: viewModel.params.stripBannedWords,
              onChanged: (value) => viewModel.updateParams(
                viewModel.params.copyWith(stripBannedWords: value),
              ),
            ),
          ],
        ),
        TextField(
          controller: _bannedWordsController,
          minLines: 2,
          maxLines: 5,
          style: const TextStyle(fontSize: 12),
          decoration: InputDecoration(
            isDense: true,
            hintText: l10n.bannedWordsHint,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
          ),
          onChanged: (value) => viewModel.updateParams(
            viewModel.params.copyWith(bannedWords: value),
          ),
        ),


      ],
    );
  }
}

/// 擦除 tag 输入框旁的历史入口：下拉展示最近记录，点选填入当前输入。
///
/// 打开前先提交当前输入，保证刚输入的内容无需失焦也能出现在下拉里；
/// 文案复用通用 `history` / `clear` / `canvasHistoryEmpty`，不新增 ARB。
class _StripTagHistoryButton extends StatefulWidget {
  const _StripTagHistoryButton({
    super.key,
    required this.onCommit,
    required this.onSelected,
    required this.onClear,
  });

  /// 打开下拉前提交当前输入，返回提交后的最新历史。
  final Future<List<String>> Function() onCommit;

  final Future<void> Function(String value) onSelected;

  final Future<void> Function() onClear;

  @override
  State<_StripTagHistoryButton> createState() => _StripTagHistoryButtonState();
}

class _StripTagHistoryButtonState extends State<_StripTagHistoryButton> {
  static const String _clearValue = '__clear_strip_tag_history__';

  Future<void> _showHistoryMenu() async {
    final entries = await widget.onCommit();
    if (!mounted) return;
    final anchor = context.findRenderObject() as RenderBox?;
    final overlay =
        Overlay.of(context).context.findRenderObject() as RenderBox?;
    if (anchor == null || overlay == null) return;
    final l10n = context.l10n;
    final items = entries.isEmpty
        ? <PopupMenuEntry<String>>[
            PopupMenuItem<String>(
              enabled: false,
              child: Text(
                l10n.canvasHistoryEmpty,
                style: const TextStyle(fontSize: 12),
              ),
            ),
          ]
        : <PopupMenuEntry<String>>[
            for (final entry in entries)
              PopupMenuItem<String>(
                value: entry,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 320),
                  child: Text(
                    entry,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
              ),
            const PopupMenuDivider(),
            PopupMenuItem<String>(
              value: _clearValue,
              child: Text(l10n.clear, style: const TextStyle(fontSize: 12)),
            ),
          ];
    final selected = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(
        Rect.fromPoints(
          anchor.localToGlobal(Offset.zero, ancestor: overlay),
          anchor.localToGlobal(
            anchor.size.bottomRight(Offset.zero),
            ancestor: overlay,
          ),
        ),
        Offset.zero & overlay.size,
      ),
      items: items,
    );
    if (selected == null) return;
    if (selected == _clearValue) {
      await widget.onClear();
    } else {
      await widget.onSelected(selected);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AppIconButton(
      icon: Icons.history,
      tooltip: context.l10n.history,
      size: 22,
      iconSize: 14,
      radius: 6,
      variant: AppIconButtonVariant.ghost,
      onPressed: _showHistoryMenu,
    );
  }
}

/// 提示词页顶部的在线 WD14 快捷卡：反推当前图片并一键写入提示词。
class _Wd14QuickCard extends StatefulWidget {
  const _Wd14QuickCard({required this.viewModel});

  final StudioViewModel viewModel;

  @override
  State<_Wd14QuickCard> createState() => _Wd14QuickCardState();
}

class _Wd14QuickCardState extends State<_Wd14QuickCard> {
  bool _busy = false;
  List<Wd14Tag> _tags = const <Wd14Tag>[];
  late final TextEditingController _endpointController;
  late final TextEditingController _tokenController;
  double _threshold = 0.35;

  @override
  void initState() {
    super.initState();
    _endpointController =
        TextEditingController(text: widget.viewModel.wd14Endpoint);
    _tokenController = TextEditingController(text: widget.viewModel.wd14Token);
    _threshold = widget.viewModel.wd14Threshold;
  }

  @override
  void dispose() {
    _endpointController.dispose();
    _tokenController.dispose();
    super.dispose();
  }

  Future<void> _pickAndTag() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.image,
      withData: true,
    );
    final bytes = result?.files.first.bytes;
    if (bytes == null) return;
    setState(() => _busy = true);
    try {
      final tags = await widget.viewModel.tagImageBytesWithWd14(bytes);
      if (mounted) setState(() => _tags = tags);
    } on Wd14Exception catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(error.message)),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _run() async {
    setState(() => _busy = true);
    try {
      final tags = await widget.viewModel.tagCurrentCanvasWithWd14();
      if (mounted) setState(() => _tags = tags);
    } on Wd14Exception catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(error.message)),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionHeader(l10n.wd14Title),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: FilledButton.icon(
                onPressed: _busy ? null : _run,
                icon: _busy
                    ? const SizedBox(
                        width: 12,
                        height: 12,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.sell_outlined, size: 16),
                label: Text(_busy ? l10n.wd14Running : l10n.wd14Run),
              ),
            ),
            const SizedBox(width: 8),
            if (_tags.isNotEmpty)
              TextButton.icon(
                onPressed: () async {
                  await widget.viewModel.applyWd14Tags(_tags);
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text(l10n.wd14Applied)),
                    );
                  }
                },
                icon: const Icon(Icons.playlist_add, size: 16),
                label: Text(l10n.wd14Apply),
              ),
          ],
        ),
        const SizedBox(height: 4),
        OutlinedButton.icon(
          onPressed: _busy ? null : _pickAndTag,
          icon: const Icon(Icons.image_outlined, size: 16),
          label: Text(l10n.wd14Pick),
        ),
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          childrenPadding: const EdgeInsets.only(bottom: 6),
          title: Text(l10n.wd14Settings, style: const TextStyle(fontSize: 12)),
          children: [
            TextField(
              controller: _endpointController,
              style: const TextStyle(fontSize: 11),
              decoration: InputDecoration(
                isDense: true,
                labelText: l10n.wd14Endpoint,
                border: OutlineInputBorder(),
              ),
              onSubmitted: (value) => widget.viewModel.setWd14Endpoint(value),
            ),
            const SizedBox(height: 6),
            TextField(
              controller: _tokenController,
              obscureText: true,
              style: const TextStyle(fontSize: 11),
              decoration: InputDecoration(
                isDense: true,
                labelText: l10n.wd14Token,
                border: OutlineInputBorder(),
              ),
              onSubmitted: (value) => widget.viewModel.setWd14Token(value),
            ),
            Row(
              children: [
                Text(l10n.wd14Threshold(_threshold.toStringAsFixed(2)),
                    style: const TextStyle(fontSize: 11)),
                Expanded(
                  child: Slider(
                    value: _threshold,
                    min: 0.05,
                    max: 0.95,
                    divisions: 18,
                    onChanged: (value) => setState(() => _threshold = value),
                    onChangeEnd: (value) =>
                        widget.viewModel.setWd14Threshold(value),
                  ),
                ),
              ],
            ),
          ],
        ),
        if (_tags.isNotEmpty) ...[
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              for (final tag in _tags)
                Chip(
                  label: Text(
                    '${tag.name} ${(tag.score * 100).round()}%',
                    style: const TextStyle(fontSize: 10),
                  ),
                  visualDensity: VisualDensity.compact,
                ),
            ],
          ),
        ],
      ],
    );
  }
}

/// 画风串固定选项：一组正/负 tag，按组选择，可配置出图后去除元数据/隐写。
class _StylePresetCard extends StatelessWidget {
  const _StylePresetCard({required this.viewModel});

  final StudioViewModel viewModel;

  void _edit(BuildContext context, {StylePreset? preset}) {
    final overlay = Overlay.of(context, rootOverlay: true);
    late OverlayEntry entry;
    entry = OverlayEntry(
      builder: (_) => _StylePresetFloatingEditor(
        viewModel: viewModel,
        preset: preset,
        onClose: () => entry.remove(),
      ),
    );
    overlay.insert(entry);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final selected = viewModel.activeStylePreset;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionHeader(l10n.styleCardTitle),
        const SizedBox(height: 6),
        StylePresetSelector(
          key: ValueKey(viewModel.activeStylePresetId),
          viewModel: viewModel,
        ),
        const SizedBox(height: 4),
        Row(
          children: [
            TextButton.icon(
              onPressed: () => _edit(context),
              icon: const Icon(Icons.add, size: 14),
              label: Text(l10n.commonAdd),
            ),
            TextButton.icon(
              onPressed: selected == null ? null : () => _edit(context, preset: selected),
              icon: const Icon(Icons.edit_outlined, size: 14),
              label: Text(l10n.commonEdit),
            ),
            TextButton.icon(
              onPressed: selected == null
                  ? null
                  : () => viewModel.removeStylePreset(selected.id),
              icon: const Icon(Icons.delete_outline, size: 14),
              label: Text(l10n.commonDelete),
            ),
          ],
        ),
        Row(
          children: [
            Expanded(
              child: Text(
                l10n.styleStripAll,
                style: const TextStyle(fontSize: 12),
              ),
            ),
            Checkbox(
              value: selected != null &&
                  (selected.stripMetadata || selected.stripStealth),
              onChanged: selected == null
                  ? null
                  : (value) => viewModel.updateStylePreset(
                        selected.copyWith(
                          stripMetadata: value ?? false,
                          stripStealth: value ?? false,
                        ),
                      ),
              visualDensity: VisualDensity.compact,
            ),
          ],
        ),
      ],
    );
  }
}

class _WeightBlock {
  const _WeightBlock({
    required this.raw,
    required this.content,
    required this.weight,
    required this.weighted,
    this.bracketed = false,
  });

  final String raw;
  final String content;
  final double weight;
  final bool weighted;
  final bool bracketed;

  String get bracketOpen =>
      raw.isNotEmpty && raw.startsWith('{') ? '{' : '[';

  String get bracketClose => bracketOpen == '{' ? '}' : ']';

  String get bracketSymbol => bracketOpen == '{' ? '{}' : '[]';

  ({String prefix, String suffix, String core}) get bracketParts {
    var prefix = '';
    var suffix = '';
    var core = raw.trim();
    while (core.length >= 2) {
      final open = core[0];
      final close = core[core.length - 1];
      final matched = (open == '{' && close == '}') ||
          (open == '[' && close == ']');
      if (!matched) break;
      prefix += open;
      suffix = '$close$suffix';
      core = core.substring(1, core.length - 1).trim();
    }
    return (prefix: prefix, suffix: suffix, core: core);
  }

  String get displayContent => bracketed ? bracketParts.core : content;

  String get bracketBadge {
    final prefix = bracketParts.prefix;
    if (prefix.isEmpty) return bracketSymbol;
    return prefix.length <= 4 ? prefix : '${prefix.substring(0, 4)}…';
  }
}

List<_WeightBlock> _parseWeightBlocks(String text) {
  final blocks = <_WeightBlock>[];
  final weightedPattern = RegExp(r'^-?(?:\d+(?:\.\d+)?|\.\d+)::');
  var i = 0;
  while (i < text.length) {
    while (i < text.length && (text[i] == ',' || text[i].trim().isEmpty)) {
      i++;
    }
    if (i >= text.length) break;

    final open = text[i];
    if (open == '{' || open == '[') {
      final closeChar = open == '{' ? '}' : ']';
      var depth = 0;
      var close = -1;
      for (var j = i; j < text.length; j++) {
        if (text[j] == open) depth++;
        if (text[j] == closeChar) {
          depth--;
          if (depth == 0) {
            close = j;
            break;
          }
        }
      }
      if (close != -1) {
        final raw = text.substring(i, close + 1);
        final content = text.substring(i + 1, close);
        blocks.add(
          _WeightBlock(
            raw: raw,
            content: content,
            weight: 1.0,
            weighted: true,
            bracketed: true,
          ),
        );
        i = close + 1;
        continue;
      }
    }

    final weighted = weightedPattern.firstMatch(text.substring(i));
    if (weighted != null) {
      final start = i;
      final sep = text.indexOf('::', i + weighted.group(0)!.length - 2);
      if (sep != -1) {
        final contentStart = sep + 2;
        final close = text.indexOf('::', contentStart);
        if (close != -1) {
          final weightText = text.substring(i, sep);
          i = close + 2;
          blocks.add(
            _WeightBlock(
              raw: text.substring(start, i),
              content: text.substring(contentStart, close),
              weight: double.tryParse(weightText) ?? 1.0,
              weighted: true,
            ),
          );
          continue;
        }
      }
    }

    // 权重块之外：按逗号或换行符切分单个 tag。
    var end = i;
    while (end < text.length &&
        text[end] != ',' &&
        text[end] != '\n' &&
        text[end] != '\r') {
      end++;
    }
    final raw = text.substring(i, end).trim();
    if (raw.isNotEmpty) {
      blocks.add(
        _WeightBlock(raw: raw, content: raw, weight: 1.0, weighted: false),
      );
    }
    i = end + 1;
  }
  return blocks;
}

String _formatWeight(double value) {
  final rounded = (value * 100).round() / 100;
  return rounded == rounded.roundToDouble()
      ? rounded.toStringAsFixed(0)
      : rounded.toString().replaceFirst(RegExp(r'0+$'), '');
}

String _combineWeightBlocks(List<_WeightBlock> blocks) {
  return blocks.map((block) {
    if (block.bracketed) return block.raw;
    if (block.weighted) {
      return '${_formatWeight(block.weight)}::${block.content}::';
    }
    return block.weight == 1.0
        ? block.content
        : '${_formatWeight(block.weight)}::${block.content}::';
  }).join(', ');
}

class _WeightValueField extends StatefulWidget {
  const _WeightValueField({
    super.key,
    required this.value,
    required this.onChanged,
  });

  final double value;
  final ValueChanged<double> onChanged;

  @override
  State<_WeightValueField> createState() => _WeightValueFieldState();
}

class _WeightValueFieldState extends State<_WeightValueField> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: _formatWeight(widget.value));
  }

  @override
  void didUpdateWidget(covariant _WeightValueField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_formatWeight(oldWidget.value) == _formatWeight(widget.value)) {
      return;
    }
    final parsed = double.tryParse(_controller.text.trim());
    if (parsed == widget.value) return;
    final text = _formatWeight(widget.value);
    _controller.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return SizedBox(
      width: 58,
      height: 28,
      child: TextField(
        controller: _controller,
        textAlign: TextAlign.center,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: colors.primary,
        ),
        decoration: const InputDecoration(
          isDense: true,
          contentPadding: EdgeInsets.symmetric(horizontal: 4, vertical: 6),
          border: OutlineInputBorder(),
        ),
        onChanged: (value) {
          final parsed = double.tryParse(value.trim());
          if (parsed != null && parsed.isFinite) {
            widget.onChanged(parsed);
          }
        },
      ),
    );
  }
}

class _TagContentField extends StatefulWidget {
  const _TagContentField({
    super.key,
    required this.content,
    required this.onChanged,
  });

  final String content;
  final ValueChanged<String> onChanged;

  @override
  State<_TagContentField> createState() => _TagContentFieldState();
}

class _TagContentFieldState extends State<_TagContentField> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.content);
  }

  @override
  void didUpdateWidget(covariant _TagContentField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_controller.text != widget.content) {
      _controller.value = TextEditingValue(
        text: widget.content,
        selection: TextSelection.collapsed(offset: widget.content.length),
      );
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return TextField(
      controller: _controller,
      maxLines: 2,
      minLines: 1,
      style: TextStyle(fontSize: 11.5, color: colors.textPrimary),
      decoration: const InputDecoration(
        isDense: true,
        contentPadding: EdgeInsets.symmetric(horizontal: 4, vertical: 5),
        border: InputBorder.none,
        hintText: 'tag',
      ),
      onChanged: widget.onChanged,
    );
  }
}

class _BracketButton extends StatelessWidget {
  const _BracketButton({
    required this.symbol,
    required this.active,
    required this.onTap,
  });

  final String symbol;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return SizedBox(
      width: 28,
      height: 28,
      child: Tooltip(
        message: symbol,
        child: InkWell(
          borderRadius: BorderRadius.circular(6),
          onTap: onTap,
          child: Container(
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: active ? colors.primaryTint : Colors.transparent,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(
                color: active ? colors.primary : colors.borderDefault,
              ),
            ),
            child: Text(
              symbol,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: active ? colors.primary : colors.textSecondary,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _StylePresetFloatingEditor extends StatefulWidget {
  const _StylePresetFloatingEditor({
    required this.viewModel,
    required this.preset,
    required this.onClose,
  });

  final StudioViewModel viewModel;
  final StylePreset? preset;
  final VoidCallback onClose;

  @override
  State<_StylePresetFloatingEditor> createState() =>
      _StylePresetFloatingEditorState();
}

class _StylePresetFloatingEditorState
    extends State<_StylePresetFloatingEditor> {
  late final TextEditingController _nameController;
  late final TextEditingController _positiveController;
  late final TextEditingController _negativeController;
  late bool _styleInMetadata;
  bool _showBlocks = false;
  Timer? _applyTimer;
  Offset? _position;
  bool _saving = false;
  final TextEditingController _newTagController = TextEditingController();
  ({bool positive, int index})? _insertingAfter;

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController(text: widget.preset?.name ?? '')
      ..addListener(_scheduleApply);
    _positiveController =
        TextEditingController(text: widget.preset?.positive ?? '')
          ..addListener(_scheduleApply);
    _negativeController =
        TextEditingController(text: widget.preset?.negative ?? '')
          ..addListener(_scheduleApply);
    _styleInMetadata = widget.preset?.styleInMetadata ?? true;
  }

  @override
  void dispose() {
    _applyTimer?.cancel();
    _nameController.dispose();
    _positiveController.dispose();
    _negativeController.dispose();
    _newTagController.dispose();
    super.dispose();
  }

  void _scheduleApply() {
    if (widget.preset == null) return;
    _applyTimer?.cancel();
    _applyTimer = Timer(const Duration(milliseconds: 160), _applyNow);
  }

  Future<void> _applyNow() async {
    final preset = widget.preset;
    final name = _nameController.text.trim();
    if (preset == null || name.isEmpty) return;
    while (_saving) {
      await Future<void>.delayed(const Duration(milliseconds: 16));
    }
    _saving = true;
    try {
      await widget.viewModel.updateStylePreset(
        preset.copyWith(
          name: name,
          positive: _positiveController.text,
          negative: _negativeController.text,
          styleInMetadata: _styleInMetadata,
        ),
      );
    } finally {
      _saving = false;
    }
  }

  Future<void> _finish() async {
    _applyTimer?.cancel();
    if (widget.preset == null) {
      await widget.viewModel.addStylePreset(
        name: _nameController.text.trim(),
        positive: _positiveController.text,
        negative: _negativeController.text,
        styleInMetadata: _styleInMetadata,
      );
    } else {
      await _applyNow();
    }
    widget.onClose();
  }

  Future<void> _discard() async {
    _applyTimer?.cancel();
    final original = widget.preset;
    if (original != null) {
      while (_saving) {
        await Future<void>.delayed(const Duration(milliseconds: 16));
      }
      await widget.viewModel.updateStylePreset(original);
    }
    if (mounted) widget.onClose();
  }

  void _adjustBlock({
    required bool positive,
    required int index,
    required double delta,
  }) {
    final controller = positive ? _positiveController : _negativeController;
    final blocks = _parseWeightBlocks(controller.text);
    if (index < 0 || index >= blocks.length) return;
    _setBlockWeight(
      positive: positive,
      index: index,
      weight: blocks[index].weight + delta,
    );
  }

  void _setBlockWeight({
    required bool positive,
    required int index,
    required double weight,
  }) {
    if (!weight.isFinite) return;
    final controller = positive ? _positiveController : _negativeController;
    final blocks = _parseWeightBlocks(controller.text);
    if (index < 0 || index >= blocks.length) return;
    final current = blocks[index];
    blocks[index] = _WeightBlock(
      raw: current.raw,
      content: current.content,
      weight: weight,
      weighted: true,
      bracketed: false,
    );
    _writeBlocks(controller, blocks);
  }

  void _writeBlocks(TextEditingController controller, List<_WeightBlock> blocks) {
    final text = _combineWeightBlocks(blocks);
    controller.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    if (mounted) setState(() {});
  }

  void _replaceParsedBlock(
    List<_WeightBlock> blocks,
    int index,
    String raw,
  ) {
    final parsed = _parseWeightBlocks(raw.trim());
    blocks.replaceRange(index, index + 1, parsed);
  }

  void _setBlockBracket({
    required bool positive,
    required int index,
    required String symbol,
  }) {
    final controller = positive ? _positiveController : _negativeController;
    final blocks = _parseWeightBlocks(controller.text);
    if (index < 0 || index >= blocks.length) return;
    final current = blocks[index];
    final open = symbol == '{}' ? '{' : '[';
    final close = symbol == '{}' ? '}' : ']';
    if (current.bracketed) {
      final inner = current.raw.substring(1, current.raw.length - 1);
      final newRaw = current.bracketSymbol == symbol
          ? inner
          : '$open$inner$close';
      _replaceParsedBlock(blocks, index, newRaw);
    } else {
      _replaceParsedBlock(blocks, index, '$open${current.content}$close');
    }
    _writeBlocks(controller, blocks);
  }

  void _adjustBlockBracket({
    required bool positive,
    required int index,
    required bool increase,
  }) {
    final controller = positive ? _positiveController : _negativeController;
    final blocks = _parseWeightBlocks(controller.text);
    if (index < 0 || index >= blocks.length) return;
    final current = blocks[index];
    if (!current.bracketed) {
      _adjustBlock(positive: positive, index: index, delta: increase ? 0.1 : -0.1);
      return;
    }
    if (increase) {
      _replaceParsedBlock(
        blocks,
        index,
        '${current.bracketOpen}${current.raw}${current.bracketClose}',
      );
    } else {
      final inner = current.raw.length >= 2
          ? current.raw.substring(1, current.raw.length - 1)
          : '';
      if (inner.trim().isEmpty) return;
      _replaceParsedBlock(blocks, index, inner);
    }
    _writeBlocks(controller, blocks);
  }

  void _setBlockContent({
    required bool positive,
    required int index,
    required String content,
  }) {
    final controller = positive ? _positiveController : _negativeController;
    final blocks = _parseWeightBlocks(controller.text);
    if (index < 0 || index >= blocks.length) return;
    final current = blocks[index];
    if (current.bracketed) {
      final parts = current.bracketParts;
      _replaceParsedBlock(
        blocks,
        index,
        '${parts.prefix}$content${parts.suffix}',
      );
    } else {
      blocks[index] = _WeightBlock(
        raw: content,
        content: content,
        weight: current.weight,
        weighted: current.weighted,
        bracketed: false,
      );
    }
    _writeBlocks(controller, blocks);
  }

  void _deleteBlock({required bool positive, required int index}) {
    final controller = positive ? _positiveController : _negativeController;
    final blocks = _parseWeightBlocks(controller.text);
    if (index < 0 || index >= blocks.length) return;
    blocks.removeAt(index);
    if (_insertingAfter?.positive == positive &&
        (_insertingAfter!.index >= index || _insertingAfter!.index == -1)) {
      _insertingAfter = null;
    }
    _writeBlocks(controller, blocks);
  }

  void _startInsert({required bool positive, required int index}) {
    setState(() {
      _insertingAfter = (positive: positive, index: index);
      _newTagController.clear();
    });
  }

  void _cancelInsert() {
    if (_insertingAfter == null) return;
    setState(() => _insertingAfter = null);
    _newTagController.clear();
  }

  void _commitInsert() {
    final target = _insertingAfter;
    final text = _newTagController.text.trim();
    if (target == null || text.isEmpty) {
      _cancelInsert();
      return;
    }
    final controller = target.positive
        ? _positiveController
        : _negativeController;
    final blocks = _parseWeightBlocks(controller.text);
    final insertAt = (target.index + 1).clamp(0, blocks.length);
    blocks.insert(
      insertAt,
      _WeightBlock(raw: text, content: text, weight: 1.0, weighted: false),
    );
    _insertingAfter = null;
    _newTagController.clear();
    _writeBlocks(controller, blocks);
  }

  Widget _buildInsertRow(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.colors;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: _newTagController,
              autofocus: true,
              style: TextStyle(fontSize: 11.5, color: colors.textPrimary),
              decoration: InputDecoration(
                isDense: true,
                hintText: l10n.styleNewTagHint,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 8,
                  vertical: 6,
                ),
                border: const OutlineInputBorder(),
              ),
              onSubmitted: (_) => _commitInsert(),
            ),
          ),
          IconButton(
            tooltip: l10n.commonSave,
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints(maxWidth: 28, maxHeight: 28),
            padding: EdgeInsets.zero,
            icon: const Icon(Icons.check_rounded, size: 16),
            onPressed: _commitInsert,
          ),
          IconButton(
            tooltip: l10n.commonCancel,
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints(maxWidth: 28, maxHeight: 28),
            padding: EdgeInsets.zero,
            icon: const Icon(Icons.close_rounded, size: 16),
            onPressed: _cancelInsert,
          ),
        ],
      ),
    );
  }

  Widget _buildBlocks({
    required BuildContext context,
    required bool positive,
  }) {
    final colors = context.colors;
    final l10n = context.l10n;
    final controller = positive ? _positiveController : _negativeController;
    final blocks = _parseWeightBlocks(controller.text);
    final insertAtStart =
        _insertingAfter?.positive == positive && _insertingAfter!.index == -1;
    return Container(
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: colors.elevatedBackground,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: colors.borderDefault),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  positive ? l10n.stylePositive : l10n.styleNegative,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: colors.textMuted,
                  ),
                ),
              ),
              TextButton.icon(
                onPressed: () => _startInsert(positive: positive, index: -1),
                icon: const Icon(Icons.add, size: 13),
                label: Text(l10n.styleInsertAtStart),
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  textStyle: const TextStyle(fontSize: 10.5),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          if (insertAtStart) _buildInsertRow(context),
          if (blocks.isEmpty && !insertAtStart)
            Text(
              l10n.affixStyleSearchEmpty,
              style: TextStyle(fontSize: 11, color: colors.textMuted),
            )
          else
            for (var i = 0; i < blocks.length; i++) ...[
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Row(
                  children: [
                    Expanded(
                      child: _TagContentField(
                        key: ValueKey('${positive ? 'p' : 'n'}:tag:$i'),
                        content: blocks[i].displayContent,
                        onChanged: (value) => _setBlockContent(
                          positive: positive,
                          index: i,
                          content: value,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: blocks[i].bracketed ? '减少一层权重符号' : '-0.1',
                      visualDensity: VisualDensity.compact,
                      constraints: const BoxConstraints(maxWidth: 26, maxHeight: 26),
                      padding: EdgeInsets.zero,
                      icon: const Icon(Icons.remove, size: 14),
                      onPressed: () => blocks[i].bracketed
                          ? _adjustBlockBracket(
                              positive: positive,
                              index: i,
                              increase: false,
                            )
                          : _adjustBlock(
                              positive: positive,
                              index: i,
                              delta: -0.1,
                            ),
                    ),
                    if (blocks[i].bracketed)
                      Container(
                        width: 58,
                        height: 28,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: colors.primaryTint,
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(color: colors.primary),
                        ),
                        child: Text(
                          blocks[i].bracketBadge,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: colors.primary,
                          ),
                        ),
                      )
                    else
                      _WeightValueField(
                        key: ValueKey(
                          '${positive ? 'p' : 'n'}:$i:${blocks[i].content}',
                        ),
                        value: blocks[i].weight,
                        onChanged: (value) => _setBlockWeight(
                          positive: positive,
                          index: i,
                          weight: value,
                        ),
                      ),
                    IconButton(
                      tooltip: blocks[i].bracketed ? '增加一层权重符号' : '+0.1',
                      visualDensity: VisualDensity.compact,
                      constraints: const BoxConstraints(maxWidth: 26, maxHeight: 26),
                      padding: EdgeInsets.zero,
                      icon: const Icon(Icons.add, size: 14),
                      onPressed: () => blocks[i].bracketed
                          ? _adjustBlockBracket(
                              positive: positive,
                              index: i,
                              increase: true,
                            )
                          : _adjustBlock(
                              positive: positive,
                              index: i,
                              delta: 0.1,
                            ),
                    ),
                    _BracketButton(
                      symbol: '[]',
                      active:
                          blocks[i].bracketed &&
                          blocks[i].bracketSymbol == '[]',
                      onTap: () => _setBlockBracket(
                        positive: positive,
                        index: i,
                        symbol: '[]',
                      ),
                    ),
                    _BracketButton(
                      symbol: '{}',
                      active:
                          blocks[i].bracketed &&
                          blocks[i].bracketSymbol == '{}',
                      onTap: () => _setBlockBracket(
                        positive: positive,
                        index: i,
                        symbol: '{}',
                      ),
                    ),
                    IconButton(
                      tooltip: l10n.styleInsertTag,
                      visualDensity: VisualDensity.compact,
                      constraints: const BoxConstraints(maxWidth: 26, maxHeight: 26),
                      padding: EdgeInsets.zero,
                      icon: const Icon(Icons.playlist_add_rounded, size: 16),
                      onPressed: () => _startInsert(positive: positive, index: i),
                    ),
                    IconButton(
                      tooltip: l10n.styleDeleteTag,
                      visualDensity: VisualDensity.compact,
                      constraints: const BoxConstraints(maxWidth: 26, maxHeight: 26),
                      padding: EdgeInsets.zero,
                      icon: const Icon(Icons.delete_outline_rounded, size: 16),
                      onPressed: () => _deleteBlock(positive: positive, index: i),
                    ),
                  ],
                ),
              ),
              if (_insertingAfter?.positive == positive &&
                  _insertingAfter!.index == i)
                _buildInsertRow(context),
            ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final size = MediaQuery.sizeOf(context);
    final width = 560.0;
    final initialLeft = (size.width - width - 24).clamp(16.0, size.width - width - 16);
    final pos = _position ?? Offset(initialLeft, 72);
    final cardMaxHeight =
        (size.height - pos.dy - 16).clamp(200.0, size.height - 100);

    return Positioned.fill(
      child: Stack(
        children: [
          Positioned(
            left: pos.dx.clamp(8.0, size.width - width - 8),
            top: pos.dy.clamp(8.0, size.height - 120),
            child: Material(
              elevation: 18,
              borderRadius: BorderRadius.circular(14),
              color: colors.cardBackground,
              clipBehavior: Clip.antiAlias,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  minWidth: width,
                  maxWidth: width,
                  maxHeight: cardMaxHeight,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onPanUpdate: (details) {
                        setState(() {
                          _position = Offset(
                            (pos.dx + details.delta.dx).clamp(
                              8.0,
                              size.width - width - 8,
                            ),
                            (pos.dy + details.delta.dy).clamp(
                              8.0,
                              size.height - 120,
                            ),
                          );
                        });
                      },
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
                        child: Row(
                          children: [
                            Icon(Icons.palette_rounded, size: 18, color: colors.primary),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                widget.preset == null
                                    ? l10n.styleAddTitle
                                    : l10n.styleEditTitle,
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w700,
                                  color: colors.textPrimary,
                                ),
                              ),
                            ),
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Container(
                                  width: 6,
                                  height: 6,
                                  decoration: BoxDecoration(
                                    color: colors.success,
                                    shape: BoxShape.circle,
                                  ),
                                ),
                                const SizedBox(width: 5),
                                Text(
                                  l10n.styleEditorLiveHint,
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    color: colors.textMuted,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(width: 4),
                            IconButton(
                              tooltip: l10n.close,
                              onPressed: _finish,
                              icon: const Icon(Icons.close, size: 18),
                            ),
                          ],
                        ),
                      ),
                    ),
                    Divider(height: 1, color: colors.borderDefault),
                    Flexible(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            TextField(
                              controller: _nameController,
                              decoration: InputDecoration(
                                labelText: l10n.styleName,
                                isDense: true,
                              ),
                            ),
                            const SizedBox(height: 8),
                            TextField(
                              controller: _positiveController,
                              minLines: 2,
                              maxLines: 5,
                              decoration: InputDecoration(
                                labelText: l10n.stylePositive,
                                isDense: true,
                              ),
                            ),
                            const SizedBox(height: 8),
                            TextField(
                              controller: _negativeController,
                              minLines: 2,
                              maxLines: 5,
                              decoration: InputDecoration(
                                labelText: l10n.styleNegative,
                                isDense: true,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Row(
                              children: [
                                OutlinedButton.icon(
                                  onPressed: () =>
                                      setState(() => _showBlocks = !_showBlocks),
                                  icon: Icon(
                                    _showBlocks
                                        ? Icons.unfold_less_rounded
                                        : Icons.unfold_more_rounded,
                                    size: 16,
                                  ),
                                  label: Text(
                                    _showBlocks
                                        ? l10n.styleCollapseWeights
                                        : l10n.styleSplitWeights,
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    l10n.styleWeightHint,
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: colors.textMuted,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            CheckboxListTile(
                              dense: true,
                              contentPadding: EdgeInsets.zero,
                              value: _styleInMetadata,
                              onChanged: (value) {
                                setState(() => _styleInMetadata = value ?? true);
                                _scheduleApply();
                              },
                              title: Text(l10n.styleInMetadata),
                            ),
                            if (_showBlocks) ...[
                              _buildBlocks(context: context, positive: true),
                              _buildBlocks(context: context, positive: false),
                            ],
                          ],
                        ),
                      ),
                    ),
                    Divider(height: 1, color: colors.borderDefault),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          TextButton(
                            onPressed: _discard,
                            child: Text(l10n.styleDiscardExit),
                          ),
                          const SizedBox(width: 8),
                          FilledButton(
                            onPressed: _finish,
                            child: Text(l10n.styleSaveAndExit),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class StylePresetComboBox extends StatefulWidget {
  final StudioViewModel viewModel;

  const StylePresetComboBox({super.key, required this.viewModel});

  @override
  State<StylePresetComboBox> createState() => StylePresetComboBoxState();
}

class StylePresetComboBoxState extends State<StylePresetComboBox> {
  final TextEditingController _controller = TextEditingController();
  final FocusNode _focusNode = FocusNode();
  final LayerLink _link = LayerLink();
  final OverlayPortalController _overlay = OverlayPortalController();
  final GlobalKey _fieldKey = GlobalKey();
  final ScrollController _listController = ScrollController();
  final Object _tapGroup = Object();
  Timer? _debounce;
  List<StylePreset> _filtered = const [];
  String _query = '';
  int _highlighted = 0;

  @override
  void initState() {
    super.initState();
    _controller.text = widget.viewModel.activeStylePreset?.name ?? '';
    _filtered = widget.viewModel.stylePresets;
    _focusNode.addListener(_onFocusChanged);
    _focusNode.onKeyEvent = _onKeyEvent;
  }

  @override
  void didUpdateWidget(covariant StylePresetComboBox oldWidget) {
    super.didUpdateWidget(oldWidget);
    final name = widget.viewModel.activeStylePreset?.name ?? '';
    if (!_focusNode.hasFocus && _controller.text != name) {
      _controller.text = name;
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _focusNode.removeListener(_onFocusChanged);
    _focusNode.dispose();
    _controller.dispose();
    _listController.dispose();
    super.dispose();
  }

  KeyEventResult _onKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    // 中文输入法组合期间方向键/回车属于候选词操作，不能拦截。
    if (_controller.value.composing.isValid) {
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      _overlay.hide();
      _focusNode.unfocus();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowDown ||
        event.logicalKey == LogicalKeyboardKey.arrowUp ||
        event.logicalKey == LogicalKeyboardKey.enter) {
      _debounce?.cancel();
      _rebuildFilter();
    }
    if (_filtered.isEmpty) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
      _moveHighlight(1);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
      _moveHighlight(-1);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.enter) {
      final typed = _controller.text.trim();
      final exact = widget.viewModel.stylePresets
          .where((preset) => preset.name.trim() == typed)
          .firstOrNull;
      _apply(exact ?? _filtered[_highlighted]);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _onFocusChanged() {
    if (_focusNode.hasFocus) {
      _query = '';
      _filtered = widget.viewModel.stylePresets;
      final activeId = widget.viewModel.activeStylePresetId;
      final activeIndex = _filtered.indexWhere((p) => p.id == activeId);
      _highlighted = activeIndex >= 0 ? activeIndex : 0;
      _overlay.show();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_listController.hasClients) return;
        final target = (_highlighted * 42.0).clamp(
          0.0,
          _listController.position.maxScrollExtent,
        );
        _listController.jumpTo(target);
      });
    } else {
      _overlay.hide();
      final current = widget.viewModel.activeStylePreset?.name ?? '';
      if (_controller.text != current) _controller.text = current;
    }
  }

  String _fold(String value) => value.toLowerCase().replaceAll(' ', '');

  bool _matches(StylePreset preset) {
    final q = _fold(_query.trim());
    if (q.isEmpty) return true;
    if (_fold(preset.name).contains(q)) return true;
    try {
      final pinyin = PinyinHelper.getPinyin(
        preset.name,
        separator: '',
      ).toLowerCase();
      if (pinyin.contains(q)) return true;
      final initials = PinyinHelper.getPinyin(
        preset.name,
        separator: ' ',
      )
          .split(' ')
          .where((part) => part.isNotEmpty)
          .map((part) => part[0])
          .join()
          .toLowerCase();
      return initials.contains(q);
    } on Object {
      return false;
    }
  }

  void _rebuildFilter() {
    final next = widget.viewModel.stylePresets.where(_matches).toList();
    if (!mounted) return;
    setState(() {
      _filtered = next;
      _highlighted = next.isEmpty
          ? 0
          : _highlighted.clamp(0, next.length - 1);
    });
  }

  void _moveHighlight(int delta) {
    if (_filtered.isEmpty) return;
    setState(() {
      _highlighted =
          (_highlighted + delta + _filtered.length) % _filtered.length;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_listController.hasClients) return;
      final target = (_highlighted * 42.0).clamp(
        0.0,
        _listController.position.maxScrollExtent,
      );
      _listController.animateTo(
        target,
        duration: const Duration(milliseconds: 100),
        curve: Curves.easeOut,
      );
    });
  }

  void _onChanged(String value) {
    _query = value;
    if (!_overlay.isShowing) _overlay.show();
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 120), _rebuildFilter);
    setState(() {});
  }

  void _apply(StylePreset preset) {
    unawaited(widget.viewModel.selectStylePreset(preset.id));
    _controller.text = preset.name;
    _query = '';
    _filtered = widget.viewModel.stylePresets;
    _focusNode.unfocus();
    _overlay.hide();
  }


  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final selected = widget.viewModel.activeStylePreset;
    return TapRegion(
      groupId: _tapGroup,
      onTapOutside: (_) {
        _overlay.hide();
        _focusNode.unfocus();
      },
      child: CompositedTransformTarget(
        link: _link,
        child: OverlayPortal(
          controller: _overlay,
          overlayChildBuilder: (context) {
            final colors = context.colors;
            return CompositedTransformFollower(
              link: _link,
              targetAnchor: Alignment.bottomLeft,
              followerAnchor: Alignment.topLeft,
              offset: const Offset(0, 6),
              child: Align(
                alignment: Alignment.topLeft,
                child: TapRegion(
                  groupId: _tapGroup,
                  child: Material(
                    elevation: 14,
                    shadowColor: Colors.black.withValues(alpha: 0.18),
                    color: colors.cardBackground,
                    borderRadius: BorderRadius.circular(12),
                    clipBehavior: Clip.antiAlias,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        maxHeight: 380,
                        minWidth: 300,
                        maxWidth: 380,
                      ),
                      child: _filtered.isEmpty
                          ? Padding(
                              padding: const EdgeInsets.fromLTRB(16, 18, 16, 18),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.search_off_rounded,
                                    size: 18,
                                    color: colors.textMuted,
                                  ),
                                  const SizedBox(width: 8),
                                  Text(
                                    l10n.affixStyleSearchEmpty,
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: colors.textMuted,
                                    ),
                                  ),
                                ],
                              ),
                            )
                          : Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Padding(
                                  padding: const EdgeInsets.fromLTRB(12, 9, 12, 7),
                                  child: Row(
                                    children: [
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 7,
                                          vertical: 2,
                                        ),
                                        decoration: BoxDecoration(
                                          color: colors.primaryTint,
                                          borderRadius: BorderRadius.circular(20),
                                        ),
                                        child: Text(
                                          '${_filtered.length} / ${widget.viewModel.stylePresets.length}',
                                          style: TextStyle(
                                            fontSize: 10.5,
                                            fontWeight: FontWeight.w600,
                                            color: colors.primary,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 10),
                                      Expanded(
                                        child: Text(
                                          l10n.affixStyleKeyboardHint,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 10.5,
                                            color: colors.textMuted,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                Divider(
                                  height: 1,
                                  thickness: 1,
                                  color: colors.borderDefault,
                                ),
                                Flexible(
                                  child: Scrollbar(
                                    controller: _listController,
                                    thumbVisibility: _filtered.length > 6,
                                    interactive: true,
                                    child: ListView.builder(
                                      controller: _listController,
                                      padding: const EdgeInsets.symmetric(vertical: 4),
                                      itemExtent: 42,
                                      key: const ValueKey('style_preset_options'),
                                      shrinkWrap: true,
                                      itemCount: _filtered.length,
                                      itemBuilder: (context, index) {
                                        final preset = _filtered[index];
                                        final isHighlighted = index == _highlighted;
                                        final isSelected = selected?.id == preset.id;
                                        return Padding(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 6,
                                          ),
                                          child: ListTile(
                                            dense: true,
                                            shape: RoundedRectangleBorder(
                                              borderRadius: BorderRadius.circular(8),
                                            ),
                                            selected: isHighlighted,
                                            selectedTileColor: colors.primaryTint,
                                            hoverColor: colors.primaryTint.withValues(
                                              alpha: 0.55,
                                            ),
                                            contentPadding: const EdgeInsets.symmetric(
                                              horizontal: 8,
                                            ),
                                            minLeadingWidth: 18,
                                            leading: Icon(
                                              isSelected
                                                  ? Icons.palette_rounded
                                                  : Icons.palette_outlined,
                                              size: 16,
                                              color: isSelected
                                                  ? colors.primary
                                                  : colors.textMuted,
                                            ),
                                            title: Text(
                                              preset.name,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: 12.5,
                                                fontWeight: isSelected
                                                    ? FontWeight.w600
                                                    : FontWeight.w500,
                                                color: colors.textPrimary,
                                              ),
                                            ),
                                            trailing: isSelected
                                                ? Icon(
                                                    Icons.check_rounded,
                                                    size: 16,
                                                    color: colors.primary,
                                                  )
                                                : null,
                                            onTap: () => _apply(preset),
                                          ),
                                        );
                                      },
                                    ),
                                  ),
                                ),
                              ],
                            ),
                    ),
                  ),
                ),
              ),
            );
          },
          child: TextFormField(
            key: _fieldKey,
            controller: _controller,
            focusNode: _focusNode,
            style: const TextStyle(fontSize: 12),
            decoration: InputDecoration(
              isDense: true,
              border: const OutlineInputBorder(),
              hintText: l10n.styleSelectHint,
              suffixIcon: selected == null
                  ? null
                  : IconButton(
                      tooltip: l10n.styleNone,
                      icon: const Icon(Icons.close, size: 16),
                      onPressed: () {
                        _controller.clear();
                        widget.viewModel.clearStylePreset();
                        _query = '';
                        _filtered = widget.viewModel.stylePresets;
                        _overlay.hide();
                        _focusNode.unfocus();
                      },
                    ),
            ),
            onTapOutside: (_) {},
            onChanged: _onChanged,
            onTap: () {
              if (!_overlay.isShowing) _overlay.show();
            },
          ),
        ),
      ),
    );
  }
}

/// 画风串卡片式选择入口：不再使用下拉框，点击后打开可搜索的画风网格。
class StylePresetSelector extends StatelessWidget {
  final StudioViewModel viewModel;

  const StylePresetSelector({super.key, required this.viewModel});

  Future<void> _openPicker(BuildContext context) async {
    await showDialog<void>(
      context: context,
      barrierDismissible: true,
      builder: (_) => _StylePresetPickerDialog(viewModel: viewModel),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    return ListenableBuilder(
      listenable: viewModel,
      builder: (context, _) {
        final selected = viewModel.activeStylePreset;
        final summary = selected?.positive.replaceAll('\n', ' ').trim() ?? '';
        return Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: () => _openPicker(context),
            child: Container(
              padding: const EdgeInsets.fromLTRB(10, 9, 8, 9),
              decoration: BoxDecoration(
                color: colors.elevatedBackground,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: selected == null
                      ? colors.borderDefault
                      : colors.primary.withValues(alpha: 0.45),
                ),
              ),
              child: Row(
                children: [
                  Container(
                    width: 32,
                    height: 32,
                    decoration: BoxDecoration(
                      color: selected == null
                          ? colors.mutedBackground
                          : colors.primaryTint,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Icon(
                      Icons.palette_outlined,
                      size: 17,
                      color: selected == null ? colors.textMuted : colors.primary,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          selected?.name ?? l10n.styleNone,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: colors.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          summary.isEmpty ? l10n.styleSelectHint : summary,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 10.5,
                            color: colors.textMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (selected != null)
                    IconButton(
                      tooltip: l10n.styleNone,
                      visualDensity: VisualDensity.compact,
                      constraints: const BoxConstraints(
                        minWidth: 30,
                        minHeight: 30,
                      ),
                      padding: EdgeInsets.zero,
                      icon: const Icon(Icons.close, size: 15),
                      onPressed: () => unawaited(viewModel.clearStylePreset()),
                    ),
                  Icon(
                    Icons.expand_more_rounded,
                    size: 18,
                    color: colors.textMuted,
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _StylePresetPickerDialog extends StatefulWidget {
  final StudioViewModel viewModel;

  const _StylePresetPickerDialog({required this.viewModel});

  @override
  State<_StylePresetPickerDialog> createState() =>
      _StylePresetPickerDialogState();
}

class _StylePresetPickerDialogState extends State<_StylePresetPickerDialog> {
  final TextEditingController _searchController = TextEditingController();
  final ScrollController _gridController = ScrollController();
  String _query = '';

  @override
  void dispose() {
    _searchController.dispose();
    _gridController.dispose();
    super.dispose();
  }

  String _fold(String value) => value.toLowerCase().replaceAll(' ', '');

  bool _matches(StylePreset preset) {
    final q = _fold(_query.trim());
    if (q.isEmpty) return true;
    final haystacks = <String>[
      preset.name,
      preset.positive,
      preset.negative,
    ];
    if (haystacks.any((text) => _fold(text).contains(q))) return true;
    try {
      final pinyin = PinyinHelper.getPinyin(
        preset.name,
        separator: '',
      ).toLowerCase();
      if (pinyin.contains(q)) return true;
      final initials = PinyinHelper.getPinyin(
        preset.name,
        separator: ' ',
      )
          .split(' ')
          .where((part) => part.isNotEmpty)
          .map((part) => part[0])
          .join()
          .toLowerCase();
      return initials.contains(q);
    } on Object {
      return false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final presets = widget.viewModel.stylePresets;
    final filtered = presets.where(_matches).toList(growable: false);
    final selectedId = widget.viewModel.activeStylePresetId;
    final width = MediaQuery.sizeOf(context).width;
    final columns = width < 640 ? 2 : 3;

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            Navigator.of(context).pop(),
      },
      child: Dialog(
        insetPadding: const EdgeInsets.all(24),
        backgroundColor: Colors.transparent,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 820, maxHeight: 620),
          child: Material(
            color: colors.cardBackground,
            borderRadius: BorderRadius.circular(16),
            clipBehavior: Clip.antiAlias,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 16, 12, 10),
                  child: Row(
                    children: [
                      Icon(Icons.palette_rounded, size: 20, color: colors.primary),
                      const SizedBox(width: 9),
                      Expanded(
                        child: Text(
                          l10n.styleCardTitle,
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                            color: colors.textPrimary,
                          ),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.only(right: 4),
                        child: Text(
                          '${filtered.length} / ${presets.length}',
                          style: TextStyle(
                            fontSize: 11,
                            color: colors.textMuted,
                          ),
                        ),
                      ),
                      if (selectedId.isNotEmpty)
                        TextButton(
                          onPressed: () {
                            unawaited(widget.viewModel.clearStylePreset());
                            Navigator.of(context).pop();
                          },
                          child: Text(l10n.styleNone),
                        ),
                      IconButton(
                        tooltip: l10n.close,
                        onPressed: () => Navigator.of(context).pop(),
                        icon: const Icon(Icons.close, size: 18),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 0, 18, 12),
                  child: TextField(
                    controller: _searchController,
                    autofocus: true,
                    style: const TextStyle(fontSize: 13),
                    decoration: InputDecoration(
                      isDense: true,
                      hintText: l10n.styleSelectHint,
                      prefixIcon: const Icon(Icons.search, size: 17),
                      suffixIcon: _query.isEmpty
                          ? null
                          : IconButton(
                              icon: const Icon(Icons.close, size: 15),
                              onPressed: () {
                                _searchController.clear();
                                setState(() => _query = '');
                              },
                            ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    onChanged: (value) => setState(() => _query = value),
                  ),
                ),
                Divider(height: 1, color: colors.borderDefault),
                Expanded(
                  child: filtered.isEmpty
                      ? Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.search_off_rounded,
                                size: 28,
                                color: colors.textMuted,
                              ),
                              const SizedBox(height: 8),
                              Text(
                                l10n.affixStyleSearchEmpty,
                                style: TextStyle(
                                  fontSize: 12,
                                  color: colors.textMuted,
                                ),
                              ),
                            ],
                          ),
                        )
                      : Scrollbar(
                          controller: _gridController,
                          thumbVisibility: filtered.length > 9,
                          interactive: true,
                          child: GridView.builder(
                          controller: _gridController,
                          padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
                          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: columns,
                            mainAxisSpacing: 10,
                            crossAxisSpacing: 10,
                            mainAxisExtent: 94,
                          ),
                          itemCount: filtered.length,
                          itemBuilder: (context, index) {
                            final preset = filtered[index];
                            final selected = preset.id == selectedId;
                            final summary = preset.positive
                                .replaceAll('\n', ' ')
                                .trim();
                            return Material(
                              color: selected
                                  ? colors.primaryTint
                                  : colors.elevatedBackground,
                              borderRadius: BorderRadius.circular(10),
                              child: InkWell(
                                borderRadius: BorderRadius.circular(10),
                                onTap: () {
                                  unawaited(
                                    widget.viewModel.selectStylePreset(preset.id),
                                  );
                                  Navigator.of(context).pop();
                                },
                                child: Container(
                                  padding: const EdgeInsets.all(10),
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(10),
                                    border: Border.all(
                                      color: selected
                                          ? colors.primary
                                          : colors.borderDefault,
                                    ),
                                  ),
                                  child: Row(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Icon(
                                        selected
                                            ? Icons.palette_rounded
                                            : Icons.palette_outlined,
                                        size: 17,
                                        color: selected
                                            ? colors.primary
                                            : colors.textMuted,
                                      ),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Text(
                                              preset.name,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: 12.5,
                                                fontWeight: FontWeight.w600,
                                                color: colors.textPrimary,
                                              ),
                                            ),
                                            const SizedBox(height: 4),
                                            Text(
                                              summary.isEmpty
                                                  ? l10n.styleNone
                                                  : summary,
                                              maxLines: 2,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: 10.5,
                                                height: 1.35,
                                                color: colors.textMuted,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      if (selected)
                                        Icon(
                                          Icons.check_circle_rounded,
                                          size: 16,
                                          color: colors.primary,
                                        ),
                                    ],
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 提示词框下方的画风串只读标签，默认折叠为一行，可展开/收起。
class _StyleTagsRow extends StatefulWidget {
  const _StyleTagsRow({required this.tags});

  final String tags;

  @override
  State<_StyleTagsRow> createState() => _StyleTagsRowState();
}

class _StyleTagsRowState extends State<_StyleTagsRow> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final trimmed = widget.tags.trim();
    if (trimmed.isEmpty) return const SizedBox.shrink();
    final colors = context.colors;
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: colors.mutedBackground,
              borderRadius: BorderRadius.circular(4),
            ),
            child: Text(
              context.l10n.styleTagLabel,
              style: TextStyle(fontSize: 10, color: colors.textSecondary),
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              trimmed,
              maxLines: _expanded ? null : 1,
              overflow: _expanded ? null : TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11, color: colors.textSecondary),
            ),
          ),
          InkWell(
            onTap: () => setState(() => _expanded = !_expanded),
            child: Padding(
              padding: const EdgeInsets.only(left: 2),
              child: Icon(
                _expanded ? Icons.expand_less : Icons.expand_more,
                size: 16,
                color: colors.textSecondary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
