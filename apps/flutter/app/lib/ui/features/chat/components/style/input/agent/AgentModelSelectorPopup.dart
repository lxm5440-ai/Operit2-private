// ignore_for_file: file_names

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';
import 'package:operit_ui/operit_ui.dart';

import 'package:operit2/ui/main/navigation/AppNavigationModels.dart';
import 'package:operit2/ui/main/screens/OperitScreens.dart';
import 'package:operit2/ui/main/screens/ScreenRouteRegistry.dart';
import 'package:operit2/ui/features/settings/models/SettingsModels.dart';

import '../../../../../../../core/model_selection/AgentModelSelectorController.dart';
import '../../../../../../../core/web_account/WebAccountProvider.dart';
import '../../../../../../../core/web_account/WebAccountStore.dart';
import '../../../../../../../core/proxy/generated/CoreProxyClients.g.dart';
import '../../../../../../../data/model_selection/AgentModelSelectorRepository.dart';
import '../../../../../../../core/proxy/generated/CoreProxyModels.g.dart'
    as core_proxy;
import '../../../../../../../l10n/generated/app_localizations.dart';
import '../../../../../../common/ThinkingLevelText.dart';
import '../../../../../../common/ModelDisplayName.dart';
import '../../../../../../common/contributions/ChatModelSelection.dart';
import '../../../../../../common/contributions/ToolPkgChatUiCatalog.dart';
import '../../../../viewmodel/ChatViewModel.dart';
import '../../../../../settings/model/ProviderLogo.dart';

class AgentModelSelectorPopup extends StatefulWidget {
  const AgentModelSelectorPopup({
    super.key,
    required this.viewModel,
    this.currentChatId,
    this.settingsRevision = 0,
    required this.onDismiss,
    required this.onModelChanged,
    this.onThinkingChanged,
    this.transitionAnimation,
  });

  final ChatViewModel viewModel;
  final String? currentChatId;

  /// Reloads model settings without closing or recreating the popup.
  final int settingsRevision;
  final VoidCallback onDismiss;
  final void Function(
    String modelId, {
    String? providerTypeId,
    String? providerName,
  })
  onModelChanged;

  /// Called with the chat model's thinking after the user sets its level.
  final ValueChanged<core_proxy.ModelThinkingSettings>? onThinkingChanged;

  /// Optional container-morph animation driving the inner content reveal.
  final Animation<double>? transitionAnimation;

  /// Creates the mutable state for the standalone model selector popup.
  @override
  State<AgentModelSelectorPopup> createState() =>
      _AgentModelSelectorPopupState();
}

class _AgentModelSelectorPopupState extends State<AgentModelSelectorPopup> {
  final AgentModelSelectorController _controller =
      AgentModelSelectorController();

  AgentModelSelectorRepository get _repository =>
      AgentModelSelectorRepository(clients: _clients);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  GeneratedCoreProxyClients get _clients => widget.viewModel.clients;

  /// Initializes model selector settings loading from warm cache when present.
  @override
  void initState() {
    super.initState();
    unawaited(WebAccountStore.load());
    _controller.cachedData = _repository.cached(widget.currentChatId);
    _controller.settingsFuture = _loadSettings(
      forceRefresh: _controller.cachedData != null,
    );
  }

  /// Loads model, context, and thinking settings for the popup.
  Future<AgentModelSelectorData> _loadSettings({bool forceRefresh = true}) {
    return _repository.fetch(
      widget.currentChatId,
      forceRefresh: forceRefresh,
    );
  }

  /// Reloads changed settings while preserving the open popup and its controls.
  @override
  void didUpdateWidget(covariant AgentModelSelectorPopup oldWidget) {
    super.didUpdateWidget(oldWidget);
    final targetChanged =
        oldWidget.currentChatId != widget.currentChatId ||
        oldWidget.viewModel != widget.viewModel;
    if (targetChanged || oldWidget.settingsRevision != widget.settingsRevision) {
      _controller.thinking = null;
      if (targetChanged) {
        _controller.cachedData = _repository.cached(widget.currentChatId);
      }
      _controller.settingsFuture = _loadSettings(forceRefresh: true);
    }
  }

  /// Applies a provider model as the chat model.
  Future<void> _selectModel(
    core_proxy.ProviderProfile provider,
    core_proxy.ModelProfile model,
  ) async {
    final viewModel = widget.viewModel;
    final chatId = widget.currentChatId;
    if (AgentModelSelectorRepository.isDisallowedChatModel(model.id)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('禁止使用autoglm作为对话主模型。对话模型和ui控制模型是分离的，请选择任意一个别的聪明的大模型。'),
        ),
      );
      return;
    }
    final selection = await ToolPkgChatUiCatalog(
      clients: viewModel.clients,
    ).loadModelSelection(chatId: chatId);
    if (!mounted ||
        widget.currentChatId != chatId ||
        widget.viewModel != viewModel) {
      return;
    }
    if (!selection.canSelectGlobal) {
      _controller.startLoad(_loadSettings());
      return;
    }
    // 选了 API 模型就不再走网页通道。
    final webConfig = await WebAccountStore.load();
    if (webConfig.chatSelected) {
      await WebAccountStore.save(webConfig.copyWith(chatSelected: false));
    }
    await _setChatModel(viewModel, chatId, provider, model);
    prewarmAgentModelSelectorData(viewModel.clients, chatId, forceRefresh: true);
    if (!mounted) return;
    widget.onModelChanged(
      model.id,
      providerTypeId: provider.providerTypeId,
      providerName: provider.name,
    );
    widget.onDismiss();
  }

  /// Selects a web-account channel (experimental) for chat sending.
  Future<void> _selectWebAccount(WebAccountProvider provider) async {
    final config = await WebAccountStore.load();
    await WebAccountStore.save(
      config.copyWith(
        enabled: true,
        providerId: provider.id,
        chatSelected: true,
      ),
    );
    if (!mounted) return;
    widget.onModelChanged(
      'web:${provider.id}',
      providerName: provider.displayName,
    );
    widget.onDismiss();
  }

  /// Sets the chat model's thinking level and shows the level it now uses.
  Future<void> _setThinkingLevel(
    AgentModelSelectorData data,
    core_proxy.ThinkingLevel level,
  ) async {
    final settings = await _setChatThinkingLevel(
      context,
      _clients,
      data,
      level,
      widget.currentChatId,
    );
    if (!mounted) {
      return;
    }
    _controller.applyThinking(
      settings,
      updatedCache: settings == null
          ? null
          : _repository.updateCachedThinkingSettings(
              widget.currentChatId,
              settings,
            ),
      reload: settings == null ? _loadSettings() : null,
    );
    if (settings != null) {
      widget.onThinkingChanged?.call(settings);
    }
  }

  /// Navigates to the model settings screen.
  void _openModelSettings() {
    widget.onDismiss();
    final entry = ScreenRouteRegistry.toEntry(
      screen: const SettingsScreenRoute(category: SettingsCategory.model),
    );
    AppRouterGateway.navigate(
      routeId: entry.routeId,
      args: entry.args,
      source: entry.source,
    );
  }

  /// Builds the model selector popup card.
  @override
  Widget build(BuildContext context) {
    final transition = widget.transitionAnimation;
    Widget buildBody() {
      final screenSize = MediaQuery.sizeOf(context);
      return ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 560,
          maxHeight: (screenSize.height * 0.82).clamp(320.0, 680.0),
        ),
        child: FutureBuilder<AgentModelSelectorData>(
            future: _controller.settingsFuture,
            initialData: _controller.cachedData,
            builder: (context, snapshot) {
              final Widget body;
              if (snapshot.hasError && snapshot.data == null) {
                body = const Padding(
                  key: ValueKey<String>('error'),
                  padding: EdgeInsets.all(12),
                  child: Text('模型配置不可用，请检查当前会话的模型绑定。'),
                );
              } else if (snapshot.data == null) {
                body = const _DelayedLoadingSpinner(
                  key: ValueKey<String>('loading'),
                );
              } else {
                final data = snapshot.data!;
                _controller.recordLoaded(data);
                body = SingleChildScrollView(
                  key: const ValueKey<String>('loaded'),
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      _LargeModelSelectorHeader(
                        providers: data.providers,
                        currentBinding: data.currentBinding,
                        onManageClick: _openModelSettings,
                      ),
                      if (!data.selection.canSelectGlobal)
                        _BoundModelSelection(
                          selection: data.selection,
                          providers: data.providers,
                        ),
                      if (data.selection.canSelectGlobal)
                        _LargeModelCardGrid(
                          clients: _clients,
                          providers: data.providers,
                          summaries: data.summaries,
                          currentBinding: data.currentBinding,
                          onSelectModel: _selectModel,
                        ),
                      if (_controller.thinking ?? data.thinkingSettings
                          case final settings?) ...<Widget>[
                        const SizedBox(height: 14),
                        _ThinkingDepthCard(
                          child: AgentThinkingLevelRow(
                            settings: settings,
                            onChanged: (level) =>
                                _setThinkingLevel(data, level),
                          ),
                        ),
                      ],
                      const SizedBox(height: 14),
                      _WebAccountModelSection(onSelect: _selectWebAccount),
                    ],
                  ),
                );
              }
              return AnimatedSwitcher(
                duration: const Duration(milliseconds: 180),
                switchInCurve: Curves.easeOutCubic,
                switchOutCurve: Curves.easeInCubic,
                child: body,
              );
            },
          ),
      );
    }

    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) => ThemeComposerPopupSurface(
        transitionAnimation: transition,
        child: buildBody(),
      ),
    );
  }
}


/// 网页账号通道（实验）选择区：选中后对话页发消息走网页版登录态，
/// 不替代 API；登录/试发在设置→模型配置的网页账号卡片里。
class _WebAccountModelSection extends StatelessWidget {
  const _WebAccountModelSection({required this.onSelect});

  final void Function(WebAccountProvider provider) onSelect;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ValueListenableBuilder<WebAccountConfig>(
      valueListenable: WebAccountStore.current,
      builder: (context, config, _) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text('网页账号通道（实验）', style: theme.textTheme.titleSmall),
            const SizedBox(height: 4),
            Text(
              '用网页版登录态发消息，非官方接口，可能限流或失效；'
              '失败会自动回退上面的 API 模型。先在设置→模型配置里登录。',
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                for (final provider in webAccountProviders)
                  ChoiceChip(
                    label: Text(
                      '${provider.displayName}'
                      ' · ${config.statusOf(provider.id).labelZh}',
                    ),
                    selected:
                        config.chatSelected &&
                        config.providerId == provider.id,
                    onSelected: (_) => onSelect(provider),
                  ),
              ],
            ),
          ],
        );
      },
    );
  }
}

/// Big header of the large model selector: title, current model, manage.
class _LargeModelSelectorHeader extends StatelessWidget {
  const _LargeModelSelectorHeader({
    required this.providers,
    required this.currentBinding,
    required this.onManageClick,
  });

  final List<core_proxy.ProviderProfile> providers;
  final core_proxy.FunctionModelBinding currentBinding;
  final VoidCallback onManageClick;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final provider = providers
        .where((item) => item.id == currentBinding.providerId)
        .firstOrNull;
    final model = provider?.models
        .where((item) => item.id == currentBinding.modelId)
        .firstOrNull;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  '选择模型',
                  style: textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  model == null
                      ? '当前：${currentBinding.modelId}'
                      : '当前：${modelDisplayName(model.id, listedName: model.listed?.name)}'
                            '${provider == null ? '' : ' · ${provider.name}'}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          TextButton.icon(
            onPressed: onManageClick,
            icon: const Icon(Icons.tune_rounded, size: 18),
            label: const Text('配置管理'),
          ),
        ],
      ),
    );
  }
}

/// Provider group tabs + two-column large model cards. Providers are the
/// groups (API providers today; a web-account provider, when present in
/// the same list, gets its own tab automatically) — no invented models.
class _LargeModelCardGrid extends StatefulWidget {
  const _LargeModelCardGrid({
    required this.clients,
    required this.providers,
    required this.summaries,
    required this.currentBinding,
    required this.onSelectModel,
  });

  final GeneratedCoreProxyClients clients;
  final List<core_proxy.ProviderProfile> providers;
  final List<core_proxy.ProviderModelSummary> summaries;
  final core_proxy.FunctionModelBinding currentBinding;
  final void Function(
    core_proxy.ProviderProfile provider,
    core_proxy.ModelProfile model,
  )
  onSelectModel;

  @override
  State<_LargeModelCardGrid> createState() => _LargeModelCardGridState();
}

class _LargeModelCardGridState extends State<_LargeModelCardGrid> {
  String? _selectedProviderId;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final providers = widget.providers;
    if (providers.isEmpty) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 24),
        child: Text('没有可用的模型，先去配置管理里添加。'),
      );
    }
    final selected = providers.firstWhere(
      (provider) =>
          provider.id ==
          (_selectedProviderId ?? widget.currentBinding.providerId),
      orElse: () => providers.first,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: <Widget>[
              for (final provider in providers) ...<Widget>[
                ChoiceChip(
                  avatar: ProviderLogo(
                    providerTypeId: provider.providerTypeId,
                    fallbackName: provider.name,
                    size: 18,
                    clients: widget.clients,
                    pluginPackageName: ProviderLogo.pluginPackageOf(
                      provider.providerTypeId,
                    ),
                  ),
                  label: Text('${provider.name} · ${provider.models.length}'),
                  selected: provider.id == selected.id,
                  onSelected: (_) =>
                      setState(() => _selectedProviderId = provider.id),
                ),
                const SizedBox(width: 8),
              ],
            ],
          ),
        ),
        const SizedBox(height: 12),
        if (selected.models.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 16),
            child: Text('这个分组下还没有模型。'),
          )
        else
          LayoutBuilder(
            builder: (context, constraints) {
              final columns = constraints.maxWidth >= 340 ? 2 : 1;
              final cardWidth =
                  (constraints.maxWidth - (columns - 1) * 10) / columns;
              return Wrap(
                spacing: 10,
                runSpacing: 10,
                children: <Widget>[
                  for (final model in selected.models)
                    SizedBox(
                      width: cardWidth,
                      child: _LargeModelCard(
                        model: model,
                        summary: widget.summaries
                            .where(
                              (summary) =>
                                  summary.providerId == selected.id &&
                                  summary.modelId == model.id,
                            )
                            .firstOrNull,
                        selected:
                            selected.id == widget.currentBinding.providerId &&
                            model.id == widget.currentBinding.modelId,
                        onTap: () => widget.onSelectModel(selected, model),
                      ),
                    ),
                ],
              );
            },
          ),
        const SizedBox(height: 4),
        Text(
          '点卡片立即切换到这个模型。',
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
            color: colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

/// One large selectable model card with a clear selected state.
class _LargeModelCard extends StatelessWidget {
  const _LargeModelCard({
    required this.model,
    required this.summary,
    required this.selected,
    required this.onTap,
  });

  final core_proxy.ModelProfile model;
  final core_proxy.ProviderModelSummary? summary;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final chips = _modelMetaChips(context, summary);
    return Material(
      color: selected
          ? colorScheme.primaryContainer
          : colorScheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () {
          HapticFeedback.lightImpact();
          onTap();
        },
        child: Container(
          constraints: const BoxConstraints(minHeight: 84),
          padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: selected
                  ? colorScheme.primary
                  : colorScheme.outlineVariant.withValues(alpha: 0.55),
              width: selected ? 2 : 1,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Expanded(
                    child: Text(
                      modelDisplayName(model.id, listedName: model.listed?.name),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: textTheme.titleSmall?.copyWith(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: selected
                            ? colorScheme.onPrimaryContainer
                            : colorScheme.onSurface,
                      ),
                    ),
                  ),
                  if (selected)
                    Icon(
                      Icons.check_circle_rounded,
                      size: 20,
                      color: colorScheme.primary,
                    ),
                ],
              ),
              if (chips.isNotEmpty) ...<Widget>[
                const SizedBox(height: 8),
                Wrap(
                  spacing: 4,
                  runSpacing: 4,
                  children: <Widget>[
                    for (final chip in chips)
                      if (chip is! SizedBox) chip,
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Thinking-depth section card under the model grid. The slider inside
/// only offers levels the current model actually supports.
class _ThinkingDepthCard extends StatelessWidget {
  const _ThinkingDepthCard({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 6),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: colorScheme.outlineVariant.withValues(alpha: 0.55),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Text(
            '思考深度',
            style: Theme.of(
              context,
            ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
          ),
          child,
        ],
      ),
    );
  }
}

class AgentModelMenuSection extends StatefulWidget {
  const AgentModelMenuSection({
    super.key,
    required this.viewModel,
    this.currentChatId,
    required this.onDismiss,
  });

  final ChatViewModel viewModel;
  final String? currentChatId;
  final VoidCallback onDismiss;

  /// Creates the mutable state for the embedded model menu section.
  @override
  State<AgentModelMenuSection> createState() => _AgentModelMenuSectionState();
}

class _AgentModelMenuSectionState extends State<AgentModelMenuSection> {
  final AgentModelSelectorController _controller =
      AgentModelSelectorController();

  AgentModelSelectorRepository get _repository =>
      AgentModelSelectorRepository(clients: _clients);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  GeneratedCoreProxyClients get _clients => widget.viewModel.clients;

  /// Loads the current model selector data when the menu section mounts.
  @override
  void initState() {
    super.initState();
    _controller.cachedData = _repository.cached(widget.currentChatId);
    _controller.settingsFuture = _loadSettings(
      forceRefresh: _controller.cachedData != null,
    );
  }

  /// Loads model selector state for the embedded input menu section.
  Future<AgentModelSelectorData> _loadSettings({bool forceRefresh = true}) {
    return _repository.fetch(
      widget.currentChatId,
      forceRefresh: forceRefresh,
    );
  }

  /// Discards model-specific settings when the menu receives a different chat.
  @override
  void didUpdateWidget(covariant AgentModelMenuSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.currentChatId != widget.currentChatId ||
        oldWidget.viewModel != widget.viewModel) {
      _controller.thinking = null;
      _controller.cachedData = _repository.cached(widget.currentChatId);
      _controller.settingsFuture = _loadSettings(forceRefresh: true);
    }
  }

  /// Selects one configured model for chat from the embedded menu.
  Future<void> _selectModel(
    core_proxy.ProviderProfile provider,
    core_proxy.ModelProfile model,
  ) async {
    final viewModel = widget.viewModel;
    final chatId = widget.currentChatId;
    if (AgentModelSelectorRepository.isDisallowedChatModel(model.id)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('禁止使用autoglm作为对话主模型。对话模型和ui控制模型是分离的，请选择任意一个别的聪明的大模型。'),
        ),
      );
      return;
    }
    final selection = await ToolPkgChatUiCatalog(
      clients: viewModel.clients,
    ).loadModelSelection(chatId: chatId);
    if (!mounted ||
        widget.currentChatId != chatId ||
        widget.viewModel != viewModel) {
      return;
    }
    if (!selection.canSelectGlobal) {
      _controller.startLoad(_loadSettings());
      return;
    }
    // 选了 API 模型就不再走网页通道。
    final webConfig = await WebAccountStore.load();
    if (webConfig.chatSelected) {
      await WebAccountStore.save(webConfig.copyWith(chatSelected: false));
    }
    await _setChatModel(viewModel, chatId, provider, model);
    prewarmAgentModelSelectorData(viewModel.clients, chatId, forceRefresh: true);
    if (!mounted) return;
    widget.onDismiss();
  }

  /// Selects a web-account channel (experimental) for chat sending.
  Future<void> _selectWebAccount(WebAccountProvider provider) async {
    final config = await WebAccountStore.load();
    await WebAccountStore.save(
      config.copyWith(
        enabled: true,
        providerId: provider.id,
        chatSelected: true,
      ),
    );
    if (!mounted) return;
    widget.onDismiss();
  }

  /// Sets the chat model's thinking level from the embedded menu.
  Future<void> _setThinkingLevel(
    AgentModelSelectorData data,
    core_proxy.ThinkingLevel level,
  ) async {
    final settings = await _setChatThinkingLevel(
      context,
      _clients,
      data,
      level,
      widget.currentChatId,
    );
    if (!mounted) {
      return;
    }
    _controller.applyThinking(
      settings,
      updatedCache: settings == null
          ? null
          : _repository.updateCachedThinkingSettings(
              widget.currentChatId,
              settings,
            ),
      reload: settings == null ? _loadSettings() : null,
    );
  }

  /// Navigates to the model settings screen from the embedded menu.
  void _openModelSettings() {
    widget.onDismiss();
    final entry = ScreenRouteRegistry.toEntry(
      screen: const SettingsScreenRoute(category: SettingsCategory.model),
    );
    AppRouterGateway.navigate(
      routeId: entry.routeId,
      args: entry.args,
      source: entry.source,
    );
  }

  /// Builds the embedded model selector row and its inline list.
  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) => FutureBuilder<AgentModelSelectorData>(
      future: _controller.settingsFuture,
      initialData: _controller.cachedData,
      builder: (context, snapshot) {
        if (snapshot.hasError && snapshot.data == null) {
          return const Padding(
            padding: EdgeInsets.all(12),
            child: Text('模型配置不可用，请检查当前会话的模型绑定。'),
          );
        }
        final data = snapshot.data;
        if (data == null) {
          return _SettingsHeaderRow(
            icon: Icons.data_object_outlined,
            title: '模型',
            value: '加载中...',
            expanded: _controller.sectionExpanded,
            onTap: _controller.toggleSection,
            onInfoClick: () {},
            showInfoButton: false,
          );
        }
        _controller.recordLoaded(data);
        if (!data.selection.canSelectGlobal) {
          return Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _BoundModelSelection(
                selection: data.selection,
                providers: data.providers,
              ),
              if (_controller.thinking ?? data.thinkingSettings case final settings?)
                AgentThinkingLevelRow(
                  settings: settings,
                  onChanged: (level) => _setThinkingLevel(data, level),
                ),
            ],
          );
        }
        final embeddedPanelColor = colorScheme.surface.withValues(alpha: 0.42);
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            _SettingsHeaderRow(
              icon: Icons.data_object_outlined,
              title: '模型',
              value: modelDisplayName(
                data.currentBinding.modelId,
                listedName: listedNameInSummaries(
                  data.summaries,
                  providerId: data.currentBinding.providerId,
                  modelId: data.currentBinding.modelId,
                ),
              ),
              expanded: _controller.sectionExpanded,
              onTap: _controller.toggleSection,
              onInfoClick: () {},
              showInfoButton: false,
            ),
            _SmoothExpandCollapse(
              expanded: _controller.sectionExpanded,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 4, 8, 6),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: ColoredBox(
                    color: embeddedPanelColor,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        _ModelSelectorItem(
                          clients: _clients,
                          popupContainerColor: embeddedPanelColor,
                          headerIcon: Icons.tune_outlined,
                          headerTitle: '选择模型',
                          providers: data.providers,
                          summaries: data.summaries,
                          currentBinding: data.currentBinding,
                          expanded: _controller.dropdownExpanded,
                          expandedProviderId: _controller.expandedProviderId,
                          expandedFamilyKey: _controller.expandedFamilyKey,
                          onExpandedChanged: _controller.setDropdownExpanded,
                          onExpandedProviderChanged:
                              _controller.setExpandedProvider,
                          onFamilyExpandedChanged:
                              _controller.setExpandedFamily,
                          onSelectModel: _selectModel,
                          onManageClick: _openModelSettings,
                          onInfoClick: () {},
                          showInfoButton: false,
                        ),
                        const SizedBox(height: 2),
                        if (_controller.thinking ?? data.thinkingSettings
                            case final settings?)
                          AgentThinkingLevelRow(
                            settings: settings,
                            onChanged: (level) =>
                                _setThinkingLevel(data, level),
                          ),
                        const SizedBox(height: 8),
                        _WebAccountModelSection(onSelect: _selectWebAccount),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
        },
      ),
    );
  }
}

/// The thinking levels of one model on a slider, weakest first.
/// Exposed for widget tests; not meant to be reused elsewhere.
@visibleForTesting
class AgentThinkingSliderRow extends StatefulWidget {
  const AgentThinkingSliderRow({
    super.key,
    required this.stops,
    required this.stop,
    required this.offStop,
    required this.onChanged,
  });

  /// The level names, at least two; a single level is shown as a fixed note.
  final List<String> stops;
  final int stop;

  /// Whether the first stop turns thinking off.
  final bool offStop;
  final ValueChanged<int> onChanged;

  /// Test hooks for locating the track and thumb in widget tests.
  @visibleForTesting
  static const Key trackKey = ValueKey<String>('agent-thinking-track');
  @visibleForTesting
  static const Key thumbKey = ValueKey<String>('agent-thinking-thumb');

  /// Creates the mutable state for the merged thinking slider.
  @override
  State<AgentThinkingSliderRow> createState() => _AgentThinkingSliderRowState();
}

class _AgentThinkingSliderRowState extends State<AgentThinkingSliderRow>
    with TickerProviderStateMixin {
  static const Duration _morphDuration = Duration(milliseconds: 380);
  static const Duration _positionDuration = Duration(milliseconds: 160);
  static const Curve _morphCurve = Curves.easeOutCubic;
  static const Curve _switchSlideCurve = Interval(
    0,
    0.5,
    curve: Curves.easeInOutCubic,
  );
  static const Curve _switchFadeCurve = Interval(
    0.42,
    0.82,
    curve: Curves.easeInOutCubic,
  );
  static const Curve _fillRevealCurve = Interval(
    0.2,
    0.85,
    curve: Curves.easeOutCubic,
  );
  static const Curve _tickRevealCurve = Interval(
    0.45,
    0.9,
    curve: Curves.easeOutCubic,
  );
  static const Curve _thumbFadeCurve = Interval(
    0.52,
    0.8,
    curve: Curves.easeOutCubic,
  );
  static const Curve _thumbScaleCurve = Interval(
    0.5,
    1,
    curve: Curves.easeOutCubic,
  );

  late final AnimationController _morph;
  late final AnimationController _position;
  late final Listenable _animations;
  int _stop = 0;
  bool _dragging = false;

  bool get _on => !(widget.offStop && _stop == 0);

  /// Initializes the selected stop position.
  @override
  void initState() {
    super.initState();
    _stop = widget.stop;
    _morph = AnimationController(
      vsync: this,
      duration: _morphDuration,
      value: _on ? 1 : 0,
    );
    _position = AnimationController(
      vsync: this,
      value: _stop / (widget.stops.length - 1),
    );
    _animations = Listenable.merge(<Listenable>[_morph, _position]);
  }

  @override
  void dispose() {
    _morph.dispose();
    _position.dispose();
    super.dispose();
  }

  /// Syncs the stop when the resolved thinking selection changes.
  @override
  void didUpdateWidget(covariant AgentThinkingSliderRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    final scaleChanged =
        oldWidget.stops.length != widget.stops.length ||
        oldWidget.offStop != widget.offStop;
    // An acknowledgement of the local selection must not restart its animation.
    final selectionChanged =
        !_dragging && oldWidget.stop != widget.stop && _stop != widget.stop;
    if (scaleChanged || selectionChanged) {
      _dragging = false;
      _stop = widget.stop;
      _syncAnimations();
    }
  }

  /// Keeps the closing knob in place and reverses the shared morph timeline.
  void _syncAnimations({bool updatePosition = true}) {
    if (updatePosition) {
      if (_on) {
        _animatePosition(_stop / (widget.stops.length - 1));
      } else {
        _position.stop();
      }
    }
    if (MediaQuery.disableAnimationsOf(context)) {
      _morph.value = _on ? 1 : 0;
    } else if (_on) {
      _morph.forward();
    } else {
      _morph.reverse();
    }
  }

  /// Moves the knob and fill together, starting from their current position.
  void _animatePosition(double fraction) {
    if (_morph.isDismissed || MediaQuery.disableAnimationsOf(context)) {
      _position.value = fraction;
      return;
    }
    _position.animateTo(
      fraction,
      duration: _positionDuration,
      curve: _morphCurve,
    );
  }

  /// Maps one track tap or drag position onto the nearest stop.
  void _applyPosition(double dx, double trackWidth) {
    final last = widget.stops.length - 1;
    // The 1.5px track border insets the positioned children, so the thumb
    // center travels between 12.5px (border + inset + half thumb) and the
    // mirrored right edge of the outer track width.
    final fraction = ((dx - 12.5) / (trackWidth - 25))
        .clamp(0.0, 1.0)
        .toDouble();
    final next = (fraction * last).round().clamp(0, last);
    if (_dragging) {
      _position.value = fraction;
    }
    if (next == _stop) {
      return;
    }
    HapticFeedback.selectionClick();
    setState(() {
      _stop = next;
    });
    _syncAnimations(updatePosition: !_dragging);
    widget.onChanged(next);
  }

  /// Settles a continuous drag onto its selected stop without another write.
  void _finishDrag() {
    if (!_dragging) {
      return;
    }
    setState(() {
      _dragging = false;
    });
    _animatePosition(_stop / (widget.stops.length - 1));
  }

  /// Builds the merged thinking toggle and quality slider row.
  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final l10n = AppLocalizations.of(context)!;
    final on = _on;
    final last = widget.stops.length - 1;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: SizedBox(
        height: 40,
        child: Row(
          children: <Widget>[
            Icon(
              Icons.psychology,
              size: 16,
              color: on
                  ? colorScheme.primary
                  : colorScheme.onSurfaceVariant.withValues(alpha: 0.7),
            ),
            const SizedBox(width: 4),
            Text('${l10n.thinkingLevelLabel}:', style: textTheme.bodySmall),
            const SizedBox(width: 6),
            AnimatedDefaultTextStyle(
              duration: _morphDuration,
              style: textTheme.bodySmall!.copyWith(
                color: on ? colorScheme.primary : colorScheme.onSurfaceVariant,
                fontWeight: on ? FontWeight.bold : FontWeight.normal,
              ),
              child: SizedBox(
                width: 64,
                child: Text(
                  widget.stops[_stop],
                  textAlign: TextAlign.end,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final trackWidth = constraints.maxWidth;
                  final travel = trackWidth - 25;
                  return GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTapUp: (details) =>
                        _applyPosition(details.localPosition.dx, trackWidth),
                    onHorizontalDragStart: (details) {
                      setState(() {
                        _dragging = true;
                      });
                      _applyPosition(details.localPosition.dx, trackWidth);
                    },
                    onHorizontalDragUpdate: (details) {
                      if (_dragging) {
                        _applyPosition(details.localPosition.dx, trackWidth);
                      }
                    },
                    onHorizontalDragEnd: (_) => _finishDrag(),
                    onHorizontalDragCancel: _finishDrag,
                    child: Center(
                      child: AnimatedBuilder(
                        animation: _animations,
                        builder: (context, child) {
                          final progress = _morph.value;
                          final fraction = _position.value;
                          final fillReveal = _fillRevealCurve.transform(
                            progress,
                          );
                          final switchSlide = _switchSlideCurve.transform(
                            progress,
                          );
                          final switchOpacity =
                              1 - _switchFadeCurve.transform(progress);
                          final tickOpacity = _tickRevealCurve.transform(
                            progress,
                          );
                          final thumbOpacity = _thumbFadeCurve.transform(
                            progress,
                          );
                          final thumbScale = _thumbScaleCurve.transform(
                            progress,
                          );
                          final thumbLeft = 3 + fraction * travel;
                          // At the final stop the gradient reaches the inner end
                          // of the pill. Position changes share the knob's value.
                          final fillWidth =
                              (19 + fraction * (travel + 3)) * fillReveal;
                          return Container(
                            key: AgentThinkingSliderRow.trackKey,
                            height: 21,
                            width: double.infinity,
                            decoration: BoxDecoration(
                              color: colorScheme.surfaceContainerHighest,
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(
                                width: 1.5,
                                color: Color.lerp(
                                  colorScheme.outline,
                                  Colors.transparent,
                                  fillReveal,
                                )!,
                              ),
                            ),
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(999),
                              child: Stack(
                                clipBehavior: Clip.none,
                                children: <Widget>[
                                  Positioned(
                                    left: 0,
                                    top: 0,
                                    bottom: 0,
                                    child: Container(
                                      width: fillWidth,
                                      decoration: BoxDecoration(
                                        borderRadius: BorderRadius.circular(
                                          999,
                                        ),
                                        gradient: LinearGradient(
                                          begin: Alignment.centerLeft,
                                          end: Alignment.centerRight,
                                          colors: <Color>[
                                            colorScheme.primary.withValues(
                                              alpha: 0.30,
                                            ),
                                            colorScheme.primary.withValues(
                                              alpha: 0.92,
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                  // Preserve the half-width switch block. Its
                                  // slide leads the dissolve and knob reveal;
                                  // closing plays the same timeline in reverse.
                                  Positioned.fill(
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 2,
                                        vertical: 3,
                                      ),
                                      child: Align(
                                        alignment: Alignment(
                                          -1 + switchSlide * 2,
                                          0,
                                        ),
                                        child: Opacity(
                                          opacity: switchOpacity,
                                          child: FractionallySizedBox(
                                            widthFactor: 0.5,
                                            child: Container(
                                              decoration: BoxDecoration(
                                                color: colorScheme.primary
                                                    .withValues(alpha: 0.55),
                                                borderRadius:
                                                    BorderRadius.circular(5),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                  for (var j = 0; j <= last; j++)
                                    Positioned(
                                      left: 11 + (j / last) * travel - 2,
                                      // Centered in the 18px border-inset track.
                                      top: 7,
                                      child: Opacity(
                                        opacity: tickOpacity,
                                        child: Container(
                                          width: 4,
                                          height: 4,
                                          decoration: BoxDecoration(
                                            color: j / last <= fraction
                                                ? colorScheme.onSurfaceVariant
                                                : colorScheme.outlineVariant,
                                            shape: BoxShape.circle,
                                          ),
                                        ),
                                      ),
                                    ),
                                  // The knob emerges after the switch starts
                                  // dissolving, and stays in place as it closes.
                                  Positioned(
                                    key: AgentThinkingSliderRow.thumbKey,
                                    left: thumbLeft,
                                    top: 1,
                                    child: AnimatedScale(
                                      scale: _dragging ? 1.14 : 1.0,
                                      duration: const Duration(
                                        milliseconds: 120,
                                      ),
                                      curve: Curves.easeOutCubic,
                                      child: Transform.scale(
                                        scale: thumbScale,
                                        child: Opacity(
                                          opacity: thumbOpacity,
                                          child: Container(
                                            width: 16,
                                            height: 16,
                                            decoration: BoxDecoration(
                                              color:
                                                  colorScheme.onSurfaceVariant,
                                              shape: BoxShape.circle,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Displays all actual sender models and explains where fixed selections are edited.
class _BoundModelSelection extends StatelessWidget {
  /// Creates a read-only model projection for a bound conversation.
  const _BoundModelSelection({
    required this.selection,
    required this.providers,
  });

  final ChatModelSelection selection;
  final List<core_proxy.ProviderProfile> providers;

  /// Shows provider-scoped bindings without offering an ineffective global switch.
  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text('当前会话模型', style: TextStyle(fontWeight: FontWeight.w600)),
          for (final participant in selection.participants) ...[
            const SizedBox(height: 8),
            Text(
              '${participant.name} · ${participant.followsGlobal ? '跟随全局' : '固定模型'}',
            ),
            Text(
              modelDisplayName(
                participant.binding.modelId,
                listedName: listedNameInProfiles(
                  providers,
                  providerId: participant.binding.providerId,
                  modelId: participant.binding.modelId,
                ),
              ),
            ),
            Text(
              providers
                      .where(
                        (provider) =>
                            provider.id == participant.binding.providerId,
                      )
                      .singleOrNull
                      ?.name ??
                  participant.binding.providerId,
            ),
          ],
          const SizedBox(height: 8),
          const Text('当前会话包含固定模型。请在角色卡设置中修改绑定，或改为“跟随全局模型”。'),
        ],
      ),
    );
  }
}

/// The chat model's thinking control: its levels on a slider, a note when there is
/// nothing to move between, or nothing when requests cannot change how it thinks.
class AgentThinkingLevelRow extends StatelessWidget {
  const AgentThinkingLevelRow({
    super.key,
    required this.settings,
    required this.onChanged,
  });

  final core_proxy.ModelThinkingSettings settings;
  final ValueChanged<core_proxy.ThinkingLevel> onChanged;

  /// Builds the control that fits the levels the model offers.
  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final levels = settings.levels;
    if (levels.isEmpty) {
      return thinkingAlwaysOn(settings.spec)
          ? _ThinkingNoteRow(text: l10n.thinkingAlwaysOn)
          : const SizedBox.shrink();
    }
    if (levels.length == 1) {
      return _ThinkingNoteRow(text: _levelStopLabel(levels.single));
    }
    final index = levels.indexWhere(
      (option) => option.level == settings.current,
    );
    if (index < 0) {
      throw StateError(
        'The thinking level in use is absent from the offered levels',
      );
    }
    return AgentThinkingSliderRow(
      stops: <String>[for (final option in levels) _levelStopLabel(option)],
      stop: index,
      offStop: levels.first.level == core_proxy.ThinkingLevel.off,
      onChanged: (stop) => onChanged(levels[stop].level),
    );
  }
}

/// Names one level on the slider in plain Chinese （不思考/低/高/最高）,
/// with the tokens a budget level asks for.
String _levelStopLabel(core_proxy.ThinkingLevelOption option) {
  final name = switch (thinkingLevelName(option.level)) {
    'off' => '不思考',
    'low' => '低',
    'medium' => '中',
    'high' => '高',
    'xhigh' || 'max' => '最高',
    'enabled' => '思考',
    final other => other,
  };
  final budget = option.budgetTokens;
  return budget == null ? name : '$name ${thinkingBudgetText(budget)}';
}

/// A thinking row with a fixed value instead of a slider.
class _ThinkingNoteRow extends StatelessWidget {
  const _ThinkingNoteRow({required this.text});

  final String text;

  /// Builds the row in the slider row's place and spacing.
  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final l10n = AppLocalizations.of(context)!;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: SizedBox(
        height: 40,
        child: Row(
          children: <Widget>[
            Icon(Icons.psychology, size: 16, color: colorScheme.primary),
            const SizedBox(width: 4),
            Text('${l10n.thinkingLevelLabel}:', style: textTheme.bodySmall),
            const SizedBox(width: 6),
            Text(
              text,
              style: textTheme.bodySmall!.copyWith(
                color: colorScheme.primary,
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Sets the chat model's thinking level, `null` when it could not be set; the user
/// is told why.
Future<core_proxy.ModelThinkingSettings?> _setChatThinkingLevel(
  BuildContext context,
  GeneratedCoreProxyClients clients,
  AgentModelSelectorData data,
  core_proxy.ThinkingLevel level,
  String? chatId,
) async {
  final messenger = ScaffoldMessenger.of(context);
  final failed = AppLocalizations.of(context)!.failed;
  try {
    final current = await ToolPkgChatUiCatalog(
      clients: clients,
    ).loadModelSelection(chatId: chatId);
    final binding = current.singleBinding;
    if (binding == null ||
        binding.providerId != data.currentBinding.providerId ||
        binding.modelId != data.currentBinding.modelId) {
      throw StateError('当前会话模型已更改，请重新选择思考等级。');
    }
    return await clients.preferencesModelConfigManager.setThinkingLevelForModel(
      providerId: data.currentBinding.providerId,
      modelId: data.currentBinding.modelId,
      level: level,
    );
  } catch (error) {
    messenger.showSnackBar(SnackBar(content: Text('$failed: $error')));
    return null;
  }
}

class _ModelSelectorItem extends StatelessWidget {
  const _ModelSelectorItem({
    required this.clients,
    required this.popupContainerColor,
    this.headerIcon = Icons.data_object_outlined,
    this.headerTitle = '模型:',
    required this.providers,
    required this.summaries,
    required this.currentBinding,
    required this.expanded,
    required this.expandedProviderId,
    required this.expandedFamilyKey,
    required this.onExpandedChanged,
    required this.onExpandedProviderChanged,
    required this.onFamilyExpandedChanged,
    required this.onSelectModel,
    required this.onManageClick,
    required this.onInfoClick,
    this.showChevron = true,
    this.showInfoButton = true,
    this.manageInHeader = false,
    this.transitionAnimation,
  });

  final GeneratedCoreProxyClients clients;
  final Color popupContainerColor;
  final IconData headerIcon;
  final String headerTitle;
  final List<core_proxy.ProviderProfile> providers;
  final List<core_proxy.ProviderModelSummary> summaries;
  final core_proxy.FunctionModelBinding currentBinding;
  final bool expanded;
  final String? expandedProviderId;
  final String? expandedFamilyKey;
  final ValueChanged<bool> onExpandedChanged;
  final ValueChanged<String?> onExpandedProviderChanged;
  final ValueChanged<String?> onFamilyExpandedChanged;
  final void Function(
    core_proxy.ProviderProfile provider,
    core_proxy.ModelProfile model,
  )
  onSelectModel;
  final VoidCallback onManageClick;
  final VoidCallback onInfoClick;
  final bool showChevron;
  final bool showInfoButton;
  final bool manageInHeader;
  final Animation<double>? transitionAnimation;

  /// Builds the model selector header and inline provider list.
  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final currentProvider = providers
        .where((provider) => provider.id == currentBinding.providerId)
        .firstOrNull;
    final currentModel = currentProvider?.models
        .where((model) => model.id == currentBinding.modelId)
        .firstOrNull;
    return Column(
      children: <Widget>[
        if (manageInHeader && currentProvider != null && currentModel != null)
          _StaggeredReveal(
            animation: transitionAnimation,
            index: 1,
            child: _CurrentModelLine(
              provider: currentProvider,
              model: currentModel,
              onManageClick: onManageClick,
            ),
          )
        else
          _SettingsHeaderRow(
            icon: headerIcon,
            title: headerTitle,
            value: modelDisplayName(
              currentBinding.modelId,
              listedName: listedNameInSummaries(
                summaries,
                providerId: currentBinding.providerId,
                modelId: currentBinding.modelId,
              ),
            ),
            expanded: expanded,
            onTap: () => onExpandedChanged(!expanded),
            onInfoClick: onInfoClick,
            showChevron: showChevron,
            showInfoButton: showInfoButton,
            trailing: manageInHeader
                ? _ManageIconButton(onPressed: onManageClick)
                : null,
          ),
        _SmoothExpandCollapse(
          expanded: expanded,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(8, 2, 8, 6),
            child: Column(
              children: <Widget>[
                if (providers.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: Text(
                      '没有可用的模型',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                for (var i = 0; i < providers.length; i++)
                  _StaggeredReveal(
                    animation: transitionAnimation,
                    index: 2 + i,
                    child: AgentModelProviderRow(
                      provider: providers[i],
                      clients: clients,
                      pluginPackageName: ProviderLogo.pluginPackageOf(
                        providers[i].providerTypeId,
                      ),
                      summaries: summaries,
                      selected:
                          providers[i].id == currentBinding.providerId &&
                          providers[i].models.any(
                            (model) => model.id == currentBinding.modelId,
                          ),
                      selectedProviderId: currentBinding.providerId,
                      selectedModelId: currentBinding.modelId,
                      expanded: expandedProviderId == providers[i].id,
                      expandedFamilyKey: expandedFamilyKey,
                      onExpandedChanged: onExpandedProviderChanged,
                      onFamilyExpandedChanged: onFamilyExpandedChanged,
                      onSelectModel: onSelectModel,
                    ),
                  ),
                if (!manageInHeader) ...[
                  const SizedBox(height: 4),
                  Align(
                    alignment: Alignment.center,
                    child: ThemeComposerTactilePress(
                      pressScale: 0.95,
                      child: InkWell(
                        mouseCursor: SystemMouseCursors.click,
                        borderRadius: BorderRadius.circular(4),
                        hoverColor: colorScheme.primary.withValues(alpha: 0.08),
                        splashColor: colorScheme.primary.withValues(alpha: 0.12),
                        highlightColor: colorScheme.primary.withValues(
                          alpha: 0.06,
                        ),
                        onTap: () {
                          HapticFeedback.lightImpact();
                          onManageClick();
                        },
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          child: Text(
                            '管理配置',
                            style: textTheme.bodySmall?.copyWith(
                              color: colorScheme.primary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// One flat provider row in the directory tree and its family/model children.
class AgentModelProviderRow extends StatelessWidget {
  const AgentModelProviderRow({
    super.key,
    required this.provider,
    required this.clients,
    required this.pluginPackageName,
    required this.summaries,
    required this.selected,
    required this.selectedProviderId,
    required this.selectedModelId,
    required this.expanded,
    required this.expandedFamilyKey,
    required this.onExpandedChanged,
    required this.onFamilyExpandedChanged,
    required this.onSelectModel,
  });

  final core_proxy.ProviderProfile provider;

  /// The Core connection a plugin package's logo is read through, and the package
  /// behind this provider when a plugin registers it.
  final GeneratedCoreProxyClients clients;
  final String? pluginPackageName;

  /// Settings each configured model runs with, catalog values included.
  final List<core_proxy.ProviderModelSummary> summaries;
  final bool selected;
  final String selectedProviderId;
  final String selectedModelId;
  final bool expanded;
  final String? expandedFamilyKey;
  final ValueChanged<String?> onExpandedChanged;
  final ValueChanged<String?> onFamilyExpandedChanged;
  final void Function(
    core_proxy.ProviderProfile provider,
    core_proxy.ModelProfile model,
  )
  onSelectModel;

  /// Builds one flat provider row plus its expandable family sections.
  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final models = provider.models;
    final hasMultipleModels = models.length > 1;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        ThemeComposerTactilePress(
          pressScale: 0.96,
          child: InkWell(
            borderRadius: BorderRadius.circular(6),
            hoverColor: colorScheme.onSurface.withValues(alpha: 0.08),
            splashColor: colorScheme.onSurface.withValues(alpha: 0.05),
            highlightColor: colorScheme.onSurface.withValues(alpha: 0.06),
            onTap: () {
              if (hasMultipleModels) {
                HapticFeedback.selectionClick();
                onExpandedChanged(expanded ? null : provider.id);
              } else if (models.isNotEmpty) {
                HapticFeedback.lightImpact();
                onSelectModel(provider, models.first);
              } else {
                HapticFeedback.selectionClick();
                onExpandedChanged(expanded ? null : provider.id);
              }
            },
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              curve: Curves.easeOutCubic,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: selected
                    ? colorScheme.primary.withValues(alpha: 0.10)
                    : expanded
                    ? colorScheme.onSurface.withValues(alpha: 0.06)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(
                  color: expanded && !selected
                      ? colorScheme.outlineVariant.withValues(alpha: 0.35)
                      : Colors.transparent,
                ),
              ),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 22),
                child: Row(
                  children: <Widget>[
                    ProviderLogo(
                      providerTypeId: provider.providerTypeId,
                      fallbackName: provider.name,
                      size: 16,
                      clients: clients,
                      pluginPackageName: pluginPackageName,
                    ),
                    const SizedBox(width: 7),
                    Expanded(
                      child: Text(
                        provider.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: textTheme.bodySmall!.copyWith(
                          color: selected
                              ? colorScheme.primary
                              : colorScheme.onSurface,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                    if (hasMultipleModels) ...<Widget>[
                      Text(
                        '${models.length}',
                        style: textTheme.labelSmall!.copyWith(
                          color: expanded
                              ? colorScheme.primary
                              : colorScheme.onSurfaceVariant,
                          fontWeight: expanded
                              ? FontWeight.w600
                              : FontWeight.normal,
                        ),
                      ),
                      const SizedBox(width: 2),
                      _AnimatedChevron(
                        expanded: expanded,
                        size: 14,
                        color: expanded
                            ? colorScheme.primary
                            : colorScheme.onSurfaceVariant,
                      ),
                    ] else ...<Widget>[
                      Flexible(
                        child: Text(
                          models.isEmpty
                              ? provider.providerTypeId
                              : models.first.id,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: textTheme.labelSmall!.copyWith(
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                      if (selected) ...<Widget>[
                        const SizedBox(width: 4),
                        Icon(Icons.check, size: 12, color: colorScheme.primary),
                      ],
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
        if (hasMultipleModels)
          _SmoothExpandCollapse(
            expanded: expanded,
            builder: (context, anim) => Container(
              margin: const EdgeInsets.only(left: 15, top: 2, bottom: 2),
              decoration: BoxDecoration(
                border: Border(
                  left: BorderSide(
                    color: colorScheme.primary.withValues(alpha: 0.24),
                    width: 1.5,
                  ),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: _familySections(context, anim),
              ),
            ),
          ),
      ],
    );
  }

  /// Returns the settings one of this provider's models runs with.
  core_proxy.ProviderModelSummary? _summaryFor(core_proxy.ModelProfile model) {
    return summaries
        .where(
          (summary) =>
              summary.providerId == provider.id && summary.modelId == model.id,
        )
        .firstOrNull;
  }

  /// Builds the family (or direct model) sections for the expanded provider.
  List<Widget> _familySections(
    BuildContext context,
    Animation<double> expandAnimation,
  ) {
    final colorScheme = Theme.of(context).colorScheme;
    final families = _modelFamilies(provider.models);
    if (families.length <= 1) {
      return <Widget>[
        Padding(
          padding: const EdgeInsets.only(left: 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              for (var i = 0; i < provider.models.length; i++)
                _StaggeredReveal(
                  animation: expandAnimation,
                  index: i,
                  child: _ModelNameRow(
                    model: provider.models[i],
                    summary: _summaryFor(provider.models[i]),
                    selected:
                        provider.id == selectedProviderId &&
                        provider.models[i].id == selectedModelId,
                    onTap: () => onSelectModel(provider, provider.models[i]),
                  ),
                ),
            ],
          ),
        ),
      ];
    }
    return <Widget>[
      for (var i = 0; i < families.length; i++) ...<Widget>[
        _StaggeredReveal(
          animation: expandAnimation,
          index: i,
          child: Padding(
            padding: const EdgeInsets.only(left: 6),
            child: _ModelFamilyRow(
              label: families[i].$1,
              count: families[i].$2.length,
              open: expandedFamilyKey == '${provider.id}||${families[i].$1}',
              onToggle: () => onFamilyExpandedChanged(
                expandedFamilyKey == '${provider.id}||${families[i].$1}'
                    ? null
                    : '${provider.id}||${families[i].$1}',
              ),
            ),
          ),
        ),
        _SmoothExpandCollapse(
          expanded: expandedFamilyKey == '${provider.id}||${families[i].$1}',
          builder: (context, familyAnim) => Container(
            margin: const EdgeInsets.only(left: 14, top: 1, bottom: 2),
            padding: const EdgeInsets.only(left: 8),
            decoration: BoxDecoration(
              border: Border(
                left: BorderSide(
                  color: colorScheme.primary.withValues(alpha: 0.22),
                  width: 1.2,
                ),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                for (var j = 0; j < families[i].$2.length; j++)
                  _StaggeredReveal(
                    animation: familyAnim,
                    index: j,
                    child: _ModelNameRow(
                      model: families[i].$2[j],
                      summary: _summaryFor(families[i].$2[j]),
                      selected:
                          provider.id == selectedProviderId &&
                          families[i].$2[j].id == selectedModelId,
                      onTap: () => onSelectModel(provider, families[i].$2[j]),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    ];
  }
}

/// One collapsible model-family row inside an expanded provider.
class _ModelFamilyRow extends StatelessWidget {
  const _ModelFamilyRow({
    required this.label,
    required this.count,
    required this.open,
    required this.onToggle,
  });

  final String label;
  final int count;
  final bool open;
  final VoidCallback onToggle;

  /// Builds one indented family row with its model count and chevron.
  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return ThemeComposerTactilePress(
      pressScale: 0.96,
      child: InkWell(
        borderRadius: BorderRadius.circular(5),
        hoverColor: colorScheme.onSurface.withValues(alpha: 0.08),
        splashColor: colorScheme.onSurface.withValues(alpha: 0.05),
        highlightColor: colorScheme.onSurface.withValues(alpha: 0.06),
        onTap: () {
          HapticFeedback.selectionClick();
          onToggle();
        },
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
          decoration: BoxDecoration(
            color: open
                ? colorScheme.primary.withValues(alpha: 0.08)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(5),
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 20),
            child: Row(
              children: <Widget>[
                Text(
                  label,
                  style: textTheme.labelSmall!.copyWith(
                    color: open ? colorScheme.primary : colorScheme.onSurface,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const Spacer(),
                Text(
                  '$count',
                  style: textTheme.labelSmall!.copyWith(
                    color: open
                        ? colorScheme.primary
                        : colorScheme.onSurfaceVariant,
                    fontWeight: open ? FontWeight.w600 : FontWeight.normal,
                  ),
                ),
                const SizedBox(width: 2),
                _AnimatedChevron(
                  expanded: open,
                  size: 12,
                  color: open
                      ? colorScheme.primary
                      : colorScheme.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Derives a model family label from the model id prefix.
String? _modelFamilyOf(String modelId) {
  const rules = <(String, String)>[
    (r'^(gpt|o[134])', 'GPT'),
    (r'^claude', 'Claude'),
    (r'^gemini', 'Gemini'),
    (r'^deepseek', 'DeepSeek'),
    (r'^llama', 'Llama'),
    (r'^qwen', 'Qwen'),
    (r'^glm', 'GLM'),
    (r'^kimi', 'Kimi'),
    (r'^doubao', 'Doubao'),
    (r'^minimax', 'MiniMax'),
  ];
  final lower = modelId.toLowerCase();
  for (final (pattern, label) in rules) {
    if (RegExp(pattern).hasMatch(lower)) {
      return label;
    }
  }
  return null;
}

/// Groups models into insertion-ordered families derived from id prefixes.
List<(String, List<core_proxy.ModelProfile>)> _modelFamilies(
  List<core_proxy.ModelProfile> models,
) {
  final families = <String, List<core_proxy.ModelProfile>>{};
  for (final model in models) {
    final family = _modelFamilyOf(model.id) ?? '其他';
    families.putIfAbsent(family, () => <core_proxy.ModelProfile>[]).add(model);
  }
  return families.entries.map((entry) => (entry.key, entry.value)).toList();
}

/// The flat single-line header showing the active chat model identity.
class _CurrentModelLine extends StatelessWidget {
  const _CurrentModelLine({
    required this.provider,
    required this.model,
    required this.onManageClick,
  });

  final core_proxy.ProviderProfile provider;
  final core_proxy.ModelProfile model;
  final VoidCallback onManageClick;

  /// Builds the flat current-model header line with the manage button.
  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 30),
        child: Row(
          children: <Widget>[
            Text(
              '模型',
              style: textTheme.labelSmall!.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Row(
                children: <Widget>[
                  Flexible(
                    flex: 3,
                    child: Text(
                      modelDisplayName(model.id, listedName: model.listed?.name),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: textTheme.bodySmall!.copyWith(
                        color: colorScheme.primary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  Text(
                    '·',
                    style: textTheme.labelSmall!.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(width: 4),
                  Flexible(
                    flex: 1,
                    child: Text(
                      provider.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: textTheme.labelSmall!.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 6),
            ThemeComposerTactilePress(
              pressScale: 0.94,
              child: InkWell(
                borderRadius: BorderRadius.circular(999),
                hoverColor: colorScheme.primary.withValues(alpha: 0.18),
                splashColor: colorScheme.primary.withValues(alpha: 0.14),
                highlightColor: colorScheme.primary.withValues(alpha: 0.10),
                onTap: () {
                  HapticFeedback.lightImpact();
                  onManageClick();
                },
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: colorScheme.primary.withValues(alpha: 0.10),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    '配置管理',
                    style: textTheme.labelSmall!.copyWith(
                      color: colorScheme.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ModelNameRow extends StatelessWidget {
  const _ModelNameRow({
    required this.model,
    required this.summary,
    required this.selected,
    required this.onTap,
  });

  final core_proxy.ModelProfile model;
  final core_proxy.ProviderModelSummary? summary;
  final bool selected;
  final VoidCallback onTap;

  /// Builds one flat selectable model row with metadata and hover only.
  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return ThemeComposerTactilePress(
      pressScale: 0.96,
      child: InkWell(
        borderRadius: BorderRadius.circular(5),
        hoverColor: colorScheme.onSurface.withValues(alpha: 0.08),
        splashColor: colorScheme.onSurface.withValues(alpha: 0.05),
        highlightColor: colorScheme.onSurface.withValues(alpha: 0.06),
        onTap: () {
          HapticFeedback.lightImpact();
          onTap();
        },
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOutCubic,
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
          constraints: const BoxConstraints(minHeight: 20),
          decoration: BoxDecoration(
            color: selected
                ? colorScheme.primary.withValues(alpha: 0.12)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(5),
          ),
          child: Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  modelDisplayName(model.id, listedName: model.listed?.name),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.labelSmall!.copyWith(
                    color: selected
                        ? colorScheme.primary
                        : colorScheme.onSurface,
                    fontWeight: selected ? FontWeight.bold : FontWeight.normal,
                  ),
                ),
              ),
              ..._modelMetaChips(context, summary),
              if (selected) ...<Widget>[
                const SizedBox(width: 4),
                Icon(Icons.check, size: 11, color: colorScheme.primary),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _ModelMetaChip extends StatelessWidget {
  const _ModelMetaChip({required this.label, this.outlined = false});

  final String label;
  final bool outlined;

  /// Builds one compact model metadata chip.
  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final decoration = outlined
        ? BoxDecoration(
            borderRadius: BorderRadius.circular(4),
            border: Border.all(color: colorScheme.outlineVariant),
          )
        : BoxDecoration(
            color: Colors.white.withValues(alpha: 0.045),
            borderRadius: BorderRadius.circular(4),
          );
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
      decoration: decoration,
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelSmall!.copyWith(
          fontSize: 10,
          letterSpacing: 0.3,
          color: colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

/// Builds the metadata chips (capability tag and context length) for one model.
List<Widget> _modelMetaChips(
  BuildContext context,
  core_proxy.ProviderModelSummary? summary,
) {
  final contextLabel = _formatContextChip(summary?.context.maxContextTokens);
  final chips = <Widget>[
    if (summary?.capabilities.directImage == true)
      const _ModelMetaChip(label: '视觉', outlined: true),
    if (summary?.thinking.supported == true)
      _ModelMetaChip(
        label: AppLocalizations.of(context)!.thinkingChip,
        outlined: true,
      ),
    if (contextLabel != null) _ModelMetaChip(label: contextLabel),
  ];
  if (chips.isEmpty) {
    return chips;
  }
  return chips
      .expand((chip) => <Widget>[const SizedBox(width: 4), chip])
      .toList();
}

/// Formats a context length token count as a compact chip label.
String? _formatContextChip(int? maxContextTokens) {
  if (maxContextTokens == null || maxContextTokens <= 0) {
    return null;
  }
  if (maxContextTokens >= 950000) {
    final millions = maxContextTokens / 1000000.0;
    final millionsRounded = millions.round();
    if ((millions - millionsRounded).abs() < 0.08) {
      return '${millionsRounded}M';
    }
    return '${millions.toStringAsFixed(1)}M';
  }
  return '${(maxContextTokens / 1000).round()}K';
}

class _SettingsHeaderRow extends StatelessWidget {
  const _SettingsHeaderRow({
    required this.icon,
    required this.title,
    required this.value,
    required this.expanded,
    required this.onTap,
    required this.onInfoClick,
    this.showChevron = true,
    this.showInfoButton = true,
    this.trailing,
  });

  final IconData icon;
  final String title;
  final String value;
  final bool expanded;
  final VoidCallback onTap;
  final VoidCallback onInfoClick;
  final bool showChevron;
  final bool showInfoButton;
  final Widget? trailing;

  /// Builds a settings header row with a value and optional chevron.
  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return ThemeComposerTactilePress(
      pressScale: 0.985,
      child: InkWell(
        onTap: () {
          HapticFeedback.selectionClick();
          onTap();
        },
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 36),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              children: <Widget>[
                Icon(
                  icon,
                  size: 16,
                  color: colorScheme.onSurfaceVariant.withValues(alpha: 0.7),
                ),
                if (showInfoButton) _InfoIconButton(onPressed: onInfoClick),
                const SizedBox(width: 12),
                Text(title, style: textTheme.bodySmall),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    value,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.end,
                    style: textTheme.bodySmall!.copyWith(
                      color: colorScheme.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (showChevron)
                  _AnimatedChevron(
                    expanded: expanded,
                    size: 20,
                    color: colorScheme.onSurfaceVariant.withValues(alpha: 0.7),
                  ),
                ?trailing,
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ManageIconButton extends StatelessWidget {
  const _ManageIconButton({required this.onPressed});

  final VoidCallback onPressed;

  /// Builds the compact manage-configurations header icon button.
  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 22,
      height: 22,
      child: IconButton(
        onPressed: onPressed,
        padding: EdgeInsets.zero,
        iconSize: 14,
        tooltip: '管理配置',
        visualDensity: VisualDensity.compact,
        icon: Icon(
          Icons.settings_outlined,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

class _InfoIconButton extends StatelessWidget {
  const _InfoIconButton({required this.onPressed});

  final VoidCallback onPressed;

  /// Builds the compact information icon button.
  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 24,
      height: 24,
      child: IconButton(
        onPressed: onPressed,
        padding: EdgeInsets.zero,
        iconSize: 16,
        icon: Icon(
          Icons.info_outline,
          color: Theme.of(
            context,
          ).colorScheme.onSurfaceVariant.withValues(alpha: 0.7),
        ),
      ),
    );
  }
}

/// Creates the first real conversation when needed and changes only its model selection.
Future<void> _setChatModel(
  ChatViewModel viewModel,
  String? chatId,
  core_proxy.ProviderProfile provider,
  core_proxy.ModelProfile model,
) async {
  final chat = viewModel.chatCore;
  final target =
      chatId ??
      await chat.createNewChat(
        setAsCurrentChat: true,
        sourceChatId: null,
        parentChatId: null,
        workspaceId: null,
        input: null,
      );
  await chat.setChatModelBinding(
    chatId: target,
    binding: core_proxy.FunctionModelBinding(
      providerId: provider.id,
      modelId: model.id,
      followsChat: false,
    ),
  );
}

/// Delays showing the cold-load spinner so fast loads never flash mid-morph.
class _DelayedLoadingSpinner extends StatefulWidget {
  const _DelayedLoadingSpinner({super.key});

  @override
  State<_DelayedLoadingSpinner> createState() => _DelayedLoadingSpinnerState();
}

class _DelayedLoadingSpinnerState extends State<_DelayedLoadingSpinner> {
  Timer? _timer;
  bool _visible = false;

  @override
  void initState() {
    super.initState();
    _timer = Timer(const Duration(milliseconds: 140), () {
      if (!mounted) return;
      setState(() => _visible = true);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 300,
      height: 96,
      child: Center(
        child: AnimatedOpacity(
          opacity: _visible ? 1.0 : 0.0,
          duration: const Duration(milliseconds: 140),
          child: const SizedBox.square(
            dimension: 20,
            child: CircularProgressIndicator(strokeWidth: 2.2),
          ),
        ),
      ),
    );
  }
}

class _StaggeredReveal extends StatelessWidget {
  const _StaggeredReveal({
    required this.animation,
    required this.index,
    required this.child,
  });

  final Animation<double>? animation;
  final int index;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final anim = animation;
    if (anim == null) return child;
    final start = (index.clamp(0, 6) * 0.055).toDouble();
    return AnimatedBuilder(
      animation: anim,
      child: child,
      builder: (context, builtChild) {
        final p = Curves.easeOutCubic.transform(
          ((anim.value - start) / 0.52).clamp(0.0, 1.0),
        );
        return Opacity(
          opacity: p,
          child: Transform.translate(
            offset: Offset(0, (1.0 - p) * 10.0),
            child: builtChild,
          ),
        );
      },
    );
  }
}

class _SmoothExpandCollapse extends StatefulWidget {
  const _SmoothExpandCollapse({
    required this.expanded,
    this.child,
    this.builder,
  }) : assert(child != null || builder != null);

  final bool expanded;
  final Widget? child;
  final Widget Function(BuildContext context, Animation<double> animation)?
  builder;

  @override
  State<_SmoothExpandCollapse> createState() => _SmoothExpandCollapseState();
}

class _SmoothExpandCollapseState extends State<_SmoothExpandCollapse>
    with SingleTickerProviderStateMixin {
  static const SpringDescription _expandSpring = SpringDescription(
    mass: 1.0,
    stiffness: 460.0,
    damping: 26.0,
  );
  static const SpringDescription _collapseSpring = SpringDescription(
    mass: 1.0,
    stiffness: 640.0,
    damping: 50.0,
  );
  static const Tolerance _springTolerance = Tolerance(
    distance: 0.001,
    velocity: 0.01,
  );

  late final AnimationController _controller;
  bool _keepMounted = false;

  @override
  void initState() {
    super.initState();
    _keepMounted = widget.expanded;
    _controller = AnimationController.unbounded(
      vsync: this,
      value: widget.expanded ? 1.0 : 0.0,
    );
  }

  @override
  void didUpdateWidget(covariant _SmoothExpandCollapse oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.expanded == widget.expanded) return;
    if (widget.expanded) {
      _keepMounted = true;
      if (MediaQuery.disableAnimationsOf(context)) {
        _controller.value = 1.0;
      } else {
        unawaited(
          _controller.animateWith(
            SpringSimulation(
              _expandSpring,
              _controller.value,
              1.0,
              1.6,
              tolerance: _springTolerance,
            ),
          ),
        );
      }
    } else {
      if (MediaQuery.disableAnimationsOf(context)) {
        _controller.value = 0.0;
        _keepMounted = false;
      } else {
        unawaited(
          _controller
              .animateWith(
                SpringSimulation(
                  _collapseSpring,
                  _controller.value,
                  0.0,
                  -1.2,
                  tolerance: _springTolerance,
                ),
              )
              .whenComplete(() {
                if (mounted && !widget.expanded && _keepMounted) {
                  setState(() => _keepMounted = false);
                }
              }),
        );
      }
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_keepMounted && !widget.expanded) {
      return const SizedBox.shrink();
    }
    final content = widget.builder?.call(context, _controller) ?? widget.child!;
    return AnimatedBuilder(
      animation: _controller,
      child: content,
      builder: (context, builtChild) {
        final t = _controller.value;
        final heightFactor = t.clamp(0.0, 1.0);
        final opacity = (t / 0.55).clamp(0.0, 1.0);
        final slideY = (1.0 - t) * -10.0;
        return ClipRect(
          child: Align(
            alignment: Alignment.topCenter,
            heightFactor: heightFactor,
            child: Opacity(
              opacity: opacity,
              child: Transform.translate(
                offset: Offset(0, slideY),
                child: builtChild,
              ),
            ),
          ),
        );
      },
    );
  }
}

class _AnimatedChevron extends StatelessWidget {
  const _AnimatedChevron({
    required this.expanded,
    required this.size,
    required this.color,
  });

  final bool expanded;
  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return AnimatedRotation(
      turns: expanded ? 0.5 : 0.0,
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutBack,
      child: Icon(Icons.keyboard_arrow_down, size: size, color: color),
    );
  }
}

