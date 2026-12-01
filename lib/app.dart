import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'camera/camera_capture.dart';
import 'camera/camera_session.dart';
import 'camera/file_pick_capture.dart';
import 'camera/live_camera_capture.dart';
import 'camera/symbol_box.dart';
import 'capture/last_commit_summary.dart';
import 'capture/page_id.dart';
import 'capture/pending_capture.dart';
import 'capture/region_feedback.dart';
import 'gemini/capture_coordinator.dart';
import 'gemini/gemini_client.dart';
import 'gemini/gemini_settings.dart';
import 'gemini/obsidian_canvas_from_gemini.dart';
import 'ocr/configurable_ocr_client.dart';
import 'ocr/mistral_ocr_client.dart';
import 'ocr/ocr_client.dart';
import 'ocr/ocr_image_prepare.dart';
import 'ocr/ocr_settings.dart';
import 'settings/bot_agent_settings.dart';
import 'settings/vault_settings_store.dart';
import 'symbols/active_pack_store.dart';
import 'symbols/default_packs.dart';
import 'symbols/pack_editor.dart';
import 'symbols/symbol_models.dart';
import 'symbols/symbol_router.dart';
import 'theme/app_theme.dart';
import 'theme/memory_hues.dart';
import 'todoist/daily_todoist_plan.dart';
import 'todoist/daily_todoist_sync.dart';
import 'todoist/ledger_linker.dart';
import 'todoist/todoist_ledger.dart';
import 'todoist/todoist_client.dart';
import 'todoist/todoist_retry.dart';
import 'todoist/todoist_settings.dart';
import 'todoist/unmatched_done_store.dart';
import 'ui/bot_agent_settings_shell.dart';
import 'ui/capture_shell.dart';
import 'ui/confirm_shell.dart';
import 'ui/folder_map_shell.dart';
import 'printables/hue_code.dart';
import 'printables/paper_kit_pdf.dart';
import 'promote/promote_service.dart';
import 'queue/capture_queue.dart';
import 'queue/file_capture_queue.dart';
import 'queue/inbox_only_commit.dart';
import 'ui/gemini_settings_shell.dart';
import 'ui/how_to_guide_shell.dart';
import 'ui/library_editor_shell.dart';
import 'ui/ocr_settings_shell.dart';
import 'ui/paper_kit_shell.dart';
import 'ui/promote_shell.dart';
import 'ui/queue_shell.dart';
import 'ui/manual_region_shell.dart';
import 'ui/settings_hub_shell.dart';
import 'ui/symbols_settings_shell.dart';
import 'ui/todoist_settings_shell.dart';
import 'ui/vault_settings_shell.dart';
import 'vault/bot_inbox_writer.dart';
import 'vault/commit_pipeline.dart';
import 'vault/local_vault_fs.dart';
import 'vault/saf_documents.dart';
import 'vault/saf_vault_fs.dart';
import 'vault/vault_bind.dart';
import 'vision/image_crop.dart';
import 'vision/page_region.dart';
import 'vault/vault_fs.dart';
import 'writers/link_writer.dart';

enum _SettingsPane {
  hub,
  guide,
  vault,
  botAgent,
  ocr,
  gemini,
  todoist,
  symbols,
  folders,
  paperKit,
  library,
}

/// Root app — symbol packs, live camera, durable Obsidian vault folder.
class HueMemoryApp extends StatefulWidget {
  const HueMemoryApp({
    super.key,
    VaultFs? vault,
    CameraCapture? camera,
    OcrClient? ocr,
    PageId? pageIds,
    VaultSettingsStore? settings,
    OcrSettingsStore? ocrSettings,
    GeminiSettingsStore? geminiSettings,
    BotAgentSettingsStore? botAgentSettings,
    TodoistSettingsStore? todoistSettings,
    UnmatchedDoneStore? unmatchedDoneStore,
    TodoistRetryStore? todoistRetryStore,
    TodoistLedgerStore? todoistLedgerStore,
    ActivePackStore? packStore,
    SymbolPack? initialPack,
    CaptureQueue? captureQueue,
    SafDocuments? safDocuments,
  })  : _vault = vault,
        _camera = camera,
        _ocr = ocr,
        _pageIds = pageIds,
        _settings = settings,
        _ocrSettings = ocrSettings,
        _geminiSettings = geminiSettings,
        _botAgentSettings = botAgentSettings,
        _todoistSettings = todoistSettings,
        _unmatchedDoneStore = unmatchedDoneStore,
        _todoistRetryStore = todoistRetryStore,
        _todoistLedgerStore = todoistLedgerStore,
        _packStore = packStore,
        _initialPack = initialPack,
        _captureQueue = captureQueue,
        _safDocuments = safDocuments;

  final VaultFs? _vault;
  final CameraCapture? _camera;
  final OcrClient? _ocr;
  final PageId? _pageIds;
  final VaultSettingsStore? _settings;
  final OcrSettingsStore? _ocrSettings;
  final GeminiSettingsStore? _geminiSettings;
  final BotAgentSettingsStore? _botAgentSettings;
  final TodoistSettingsStore? _todoistSettings;
  final UnmatchedDoneStore? _unmatchedDoneStore;
  final TodoistRetryStore? _todoistRetryStore;
  final TodoistLedgerStore? _todoistLedgerStore;
  final ActivePackStore? _packStore;
  final SymbolPack? _initialPack;
  final CaptureQueue? _captureQueue;
  final SafDocuments? _safDocuments;

  @override
  State<HueMemoryApp> createState() => _HueMemoryAppState();
}

class _HueMemoryAppState extends State<HueMemoryApp> {
  late final VaultSettingsStore _vaultSettings =
      widget._settings ?? PrefsVaultSettingsStore();
  late final OcrSettingsStore _ocrSettings = widget._ocrSettings ??
      PrefsOcrSettingsStore(
        envApiKey: Platform.environment['MISTRAL_API_KEY'] ?? '',
      );
  late final GeminiSettingsStore _geminiSettings = widget._geminiSettings ??
      PrefsGeminiSettingsStore(
        envApiKey: Platform.environment['GEMINI_API_KEY'] ?? '',
      );
  late final BotAgentSettingsStore _botAgentSettings =
      widget._botAgentSettings ?? PrefsBotAgentSettingsStore();
  late final TodoistSettingsStore _todoistSettings = widget._todoistSettings ??
      PrefsTodoistSettingsStore(
        envApiToken: Platform.environment['TODOIST_API_TOKEN'] ?? '',
      );
  late final UnmatchedDoneStore _unmatchedDoneStore =
      widget._unmatchedDoneStore ?? PrefsUnmatchedDoneStore();
  late final TodoistRetryStore _todoistRetryStore =
      widget._todoistRetryStore ?? PrefsTodoistRetryStore();
  late final TodoistLedgerStore _todoistLedgerStore =
      widget._todoistLedgerStore ?? PrefsTodoistLedgerStore();
  final GlobalKey<NavigatorState> _navKey = GlobalKey<NavigatorState>();
  final CaptureSessionPrefs _captureSession = CaptureSessionPrefs();

  /// Live viewfinder on every platform so camera chrome (hue frame) is always
  /// exercised. Android uses the device camera; desktop loads the sample page
  /// into [FakeCameraSession] inside the same [LiveCameraShell].
  late final CameraCapture _shutterCamera = widget._camera ??
      LiveCameraCapture(
        navigatorKey: _navKey,
        sessionPrefs: _captureSession,
        sessionFactory: Platform.isAndroid
            ? null
            : () async {
                final data = await rootBundle.load('assets/sample_page.png');
                return FakeCameraSession(
                  imageBytes: data.buffer.asUint8List(),
                  imageExtension: 'png',
                );
              },
      );
  late final FilePickCapture _filePickCamera = const FilePickCapture();
  late final OcrClient _ocr = widget._ocr ??
      ConfigurableOcrClient(settings: _ocrSettings);
  late final PageId _pageIds = widget._pageIds ?? PageId();
  late final ActivePackStore _packStore =
      widget._packStore ?? ActivePackStore();
  late final CaptureQueue _captureQueue =
      widget._captureQueue ?? FileCaptureQueue();
  late final SafDocuments _safDocuments =
      widget._safDocuments ?? PluginSafDocuments();

  VaultFs? _vault;
  String _vaultLabel = 'Loading vault…';
  String _ocrModeLabel = 'OCR: mock';
  String _geminiModeLabel = 'Gemini: off';
  BotAgentSettings _botAgent = const BotAgentSettings();
  String _botAgentLabel = 'Bot agent: off';
  String _todoistLabel = 'Todoist: off';
  SymbolPack _activePack = DefaultPacks.zettelkastenInk;
  List<SymbolPack> _availablePacks = const [DefaultPacks.zettelkastenInk];
  bool _ready = false;

  String get _shutterHint => Platform.isAndroid && widget._camera == null
      ? 'Shutter = live camera\nGallery = pick a photo'
      : 'Shutter = camera chrome (sample)\nGallery = pick a photo';

  @override
  void initState() {
    super.initState();
    _bootstrap();
  }

  String _labelFor(VaultFs vault) {
    if (vault is LocalVaultFs) return vault.rootPath;
    if (vault is SafVaultFs) return safVaultLabel(vault.treeUri);
    return 'Injected vault';
  }

  Future<void> _bootstrap() async {
    await _refreshOcrLabel();
    await _refreshGeminiLabel();
    await _refreshBotAgent();
    await _refreshTodoistLabel();
    try {
      _availablePacks = await _packStore.availablePacks();
      _activePack = widget._initialPack ?? await _packStore.activePack();
      _syncCameraPack();
    } catch (_) {
      _activePack = DefaultPacks.zettelkastenInk;
      _availablePacks = const [DefaultPacks.zettelkastenInk];
      _syncCameraPack();
    }

    if (widget._vault != null) {
      setState(() {
        _vault = widget._vault;
        _vaultLabel = _labelFor(widget._vault!);
        _ready = true;
      });
      return;
    }

    try {
      final saved = await _vaultSettings.readVaultRoot();
      final resolved = await resolvePersistedVaultRoot(
        saved: saved,
        documents: _safDocuments,
        fallbackDirectory: defaultVaultDirectory,
      );
      final bound = resolved.bound;
      // Only rewrite prefs when restore succeeded and the bound root changed
      // (e.g. normalize document URI → bare tree). Never clobber a content://
      // pick with the app-default path after a revoked/flaky grant.
      if (resolved.restoredFromPrefs && bound.persist != saved) {
        await _vaultSettings.writeVaultRoot(bound.persist);
      } else if (!resolved.restoredFromPrefs &&
          resolved.repickHint == null &&
          bound.persist != saved) {
        await _vaultSettings.writeVaultRoot(bound.persist);
      }
      if (!mounted) return;
      setState(() {
        _vault = bound.vault;
        _vaultLabel = resolved.repickHint != null
            ? 'Choose vault folder again'
            : bound.label;
        _ready = true;
      });
      if (resolved.repickHint != null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(resolved.repickHint!),
            backgroundColor: MemoryHues.danger,
          ),
        );
      }
    } catch (_) {
      try {
        final root = await defaultVaultDirectory();
        final bound = bindVaultRoot(
          rootRef: root.path,
          documents: _safDocuments,
        );
        await _vaultSettings.writeVaultRoot(bound.persist);
        if (!mounted) return;
        setState(() {
          _vault = bound.vault;
          _vaultLabel = bound.label;
          _ready = true;
        });
      } catch (_) {
        if (!mounted) return;
        setState(() {
          _vaultLabel = 'Vault error — use Settings → Vault to choose a folder';
          _ready = true;
        });
      }
    }
  }

  Future<void> _refreshOcrLabel() async {
    final cfg = await _ocrSettings.read();
    if (!mounted) return;
    setState(() {
      _ocrModeLabel = cfg.shouldUseLive ? 'OCR: Mistral (live)' : 'OCR: mock';
    });
  }

  Future<void> _refreshGeminiLabel() async {
    final cfg = await _geminiSettings.read();
    if (!mounted) return;
    setState(() {
      _geminiModeLabel = cfg.shouldUseLive
          ? 'Gemini: ${cfg.modelsLabel} (live)'
          : 'Gemini: off';
    });
  }

  Future<void> _refreshBotAgent() async {
    final cfg = await _botAgentSettings.read();
    if (!mounted) return;
    setState(() {
      _botAgent = cfg;
      _botAgentLabel = cfg.enabled
          ? 'Bot agent: ${cfg.normalizedInboxFolder}'
          : 'Bot agent: off';
    });
    _syncCameraPack();
  }

  Future<void> _refreshTodoistLabel() async {
    final cfg = await _todoistSettings.read();
    if (!mounted) return;
    setState(() {
      _todoistLabel = cfg.hasToken ? 'Todoist: token set' : 'Todoist: off';
    });
  }

  void _syncCameraPack() {
    final cam = _shutterCamera;
    if (cam is LiveCameraCapture) {
      cam.pack = _activePack;
      cam.botAgentMode = _botAgent.enabled;
    }
  }

  /// [rootRef] is a filesystem path or a durable `content://` tree URI.
  Future<void> _setVaultRoot(String rootRef) async {
    final bound = bindVaultRoot(
      rootRef: rootRef,
      documents: _safDocuments,
    );
    await verifyVaultWritable(bound.vault);
    // Persistable grant must exist for content:// roots to survive process death.
    if (isSafTreeUri(bound.persist)) {
      final grants = await _safDocuments.persistedPermissions();
      final ok = grants.any(
        (g) => g.write && safSameTreeUri(g.uri, bound.persist),
      );
      if (!ok) {
        throw VaultBindException(
          'Android did not keep folder permission. '
          'Choose the Obsidian vault folder again.',
        );
      }
    }
    await _vaultSettings.writeVaultRoot(bound.persist);
    // Pack config stays in app prefs — never scaffold symbol-journal/packs/.
    setState(() {
      _vault = bound.vault;
      _vaultLabel = bound.label;
    });
  }

  Future<void> _selectPack(SymbolPack pack) async {
    final vault = _vault;
    await _packStore.setActivePack(pack, vault: vault);
    setState(() => _activePack = pack);
    _syncCameraPack();
  }

  Future<void> _saveCustomPack(SymbolPack pack) async {
    final vault = _vault;
    await _packStore.saveCustomPack(pack, vault: vault, activate: true);
    final packs = await _packStore.availablePacks();
    final active = await _packStore.activePack();
    setState(() {
      _availablePacks = packs;
      _activePack = active;
    });
  }

  Future<void> _savePackEdits(SymbolPack pack) async {
    final vault = _vault;
    await _packStore.savePackEdits(pack, vault: vault);
    final packs = await _packStore.availablePacks();
    setState(() {
      _availablePacks = packs;
      _activePack = pack;
    });
  }

  Future<void> _restoreRemovedDefaults() async {
    final restored =
        await _packStore.restoreRemovedDefaults(_activePack.id);
    final packs = await _packStore.availablePacks();
    setState(() {
      _availablePacks = packs;
      _activePack = restored;
    });
    _syncCameraPack();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'hue-memory',
      navigatorKey: _navKey,
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light(),
      home: !_ready || _vault == null
          ? const Scaffold(
              backgroundColor: MemoryHues.paper,
              body: Center(child: CircularProgressIndicator()),
            )
          : _HomeNavigator(
              vault: _vault!,
              vaultLabel: _vaultLabel,
              ocrModeLabel: _ocrModeLabel,
              geminiModeLabel: _geminiModeLabel,
              botAgent: _botAgent,
              botAgentLabel: _botAgentLabel,
              todoistLabel: _todoistLabel,
              shutterHint: _botAgent.enabled
                  ? 'Shutter = inbox canvas\nGallery = pick a photo'
                  : _shutterHint,
              shutterCamera: _shutterCamera,
              filePickCamera: _filePickCamera,
              ocr: _ocr,
              ocrSettings: _ocrSettings,
              geminiSettings: _geminiSettings,
              botAgentSettings: _botAgentSettings,
              todoistSettings: _todoistSettings,
              unmatchedDoneStore: _unmatchedDoneStore,
              todoistRetryStore: _todoistRetryStore,
              todoistLedgerStore: _todoistLedgerStore,
              pageIds: _pageIds,
              activePack: _activePack,
              availablePacks: _availablePacks,
              captureQueue: _captureQueue,
              safDocuments: _safDocuments,
              onVaultRootChanged: _setVaultRoot,
              onUseDefaultVault: () async {
                final dir = await defaultVaultDirectory();
                await _setVaultRoot(dir.path);
              },
              onOcrSettingsChanged: _refreshOcrLabel,
              onGeminiSettingsChanged: _refreshGeminiLabel,
              onBotAgentSettingsChanged: _refreshBotAgent,
              onTodoistSettingsChanged: _refreshTodoistLabel,
              onSelectPack: _selectPack,
              onSaveCustomPack: _saveCustomPack,
              onSavePackEdits: _savePackEdits,
              onRestoreRemovedDefaults: _restoreRemovedDefaults,
              loadBasePack: _packStore.basePackFor,
            ),
    );
  }
}

LastCommitSummary lastCommitSummaryFromResult({
  required CommitResult result,
  required SymbolPack pack,
  required String symbolId,
}) {
  final sym = pack.byId(symbolId) ?? pack.byId(result.symbolId);
  final sync = result.todoistSync;
  if (sync != null) {
    return LastCommitSummary(
      fileName: sync.snackbarMessage,
      folder: 'Todoist Inbox',
      at: DateTime.now(),
      symbolId: symbolId,
      glyph: sym?.primaryGlyph ?? '·',
    );
  }
  final primary = result.primaryPath;
  final fileName = p.basename(primary);
  final dir = p.dirname(primary);
  final folder = dir == '.' || dir.isEmpty
      ? (sym?.folder ?? 'vault')
      : dir;
  return LastCommitSummary(
    fileName: fileName,
    folder: folder,
    at: DateTime.now(),
    symbolId: symbolId,
    glyph: sym?.primaryGlyph ?? '?',
  );
}

/// App-documents `hue-memory-vault` — durable default for Linux demos.
Future<Directory> defaultVaultDirectory() async {
  final docs = await getApplicationDocumentsDirectory();
  final dir = Directory(p.join(docs.path, 'hue-memory-vault'));
  if (!dir.existsSync()) {
    dir.createSync(recursive: true);
  }
  return dir;
}

class _HomeNavigator extends StatefulWidget {
  const _HomeNavigator({
    required this.vault,
    required this.vaultLabel,
    required this.ocrModeLabel,
    required this.geminiModeLabel,
    required this.botAgent,
    required this.botAgentLabel,
    required this.todoistLabel,
    required this.shutterHint,
    required this.shutterCamera,
    required this.filePickCamera,
    required this.ocr,
    required this.ocrSettings,
    required this.geminiSettings,
    required this.botAgentSettings,
    required this.todoistSettings,
    required this.unmatchedDoneStore,
    required this.todoistRetryStore,
    required this.todoistLedgerStore,
    required this.pageIds,
    required this.activePack,
    required this.availablePacks,
    required this.captureQueue,
    required this.safDocuments,
    required this.onVaultRootChanged,
    required this.onUseDefaultVault,
    required this.onOcrSettingsChanged,
    required this.onGeminiSettingsChanged,
    required this.onBotAgentSettingsChanged,
    required this.onTodoistSettingsChanged,
    required this.onSelectPack,
    required this.onSaveCustomPack,
    required this.onSavePackEdits,
    required this.onRestoreRemovedDefaults,
    required this.loadBasePack,
  });

  final VaultFs vault;
  final String vaultLabel;
  final String ocrModeLabel;
  final String geminiModeLabel;
  final BotAgentSettings botAgent;
  final String botAgentLabel;
  final String todoistLabel;
  final String shutterHint;
  final CameraCapture shutterCamera;
  final CameraCapture filePickCamera;
  final OcrClient ocr;
  final OcrSettingsStore ocrSettings;
  final GeminiSettingsStore geminiSettings;
  final BotAgentSettingsStore botAgentSettings;
  final TodoistSettingsStore todoistSettings;
  final UnmatchedDoneStore unmatchedDoneStore;
  final TodoistRetryStore todoistRetryStore;
  final TodoistLedgerStore todoistLedgerStore;
  final PageId pageIds;
  final SymbolPack activePack;
  final List<SymbolPack> availablePacks;
  final CaptureQueue captureQueue;
  final SafDocuments safDocuments;
  final Future<void> Function(String rootRef) onVaultRootChanged;
  final Future<void> Function() onUseDefaultVault;
  final Future<void> Function() onOcrSettingsChanged;
  final Future<void> Function() onGeminiSettingsChanged;
  final Future<void> Function() onBotAgentSettingsChanged;
  final Future<void> Function() onTodoistSettingsChanged;
  final Future<void> Function(SymbolPack pack) onSelectPack;
  final Future<void> Function(SymbolPack pack) onSaveCustomPack;
  final Future<void> Function(SymbolPack pack) onSavePackEdits;
  final Future<void> Function() onRestoreRemovedDefaults;
  final Future<SymbolPack> Function(String packId) loadBasePack;

  @override
  State<_HomeNavigator> createState() => _HomeNavigatorState();
}

class _HomeNavigatorState extends State<_HomeNavigator> {
  late CommitPipeline _pipeline = _buildPipeline(widget.vault, widget.activePack);
  late CaptureCoordinator _coordinator = _buildCoordinator();

  CommitPipeline _buildPipeline(VaultFs vault, SymbolPack pack) {
    return CommitPipeline(
      vault: vault,
      router: SymbolRouter(pack: pack),
      dailyTodoistSyncFactory: _resolveDailyTodoistSync,
    );
  }

  Future<DailyTodoistSync?> _resolveDailyTodoistSync() async {
    final cfg = await widget.todoistSettings.read();
    if (!cfg.hasToken) return null;
    return DailyTodoistSync(
      client: TodoistClient(apiToken: cfg.apiToken),
      unmatchedStore: widget.unmatchedDoneStore,
      retryStore: widget.todoistRetryStore,
      ledgerStore: widget.todoistLedgerStore,
    );
  }

  CaptureCoordinator _buildCoordinator() {
    return CaptureCoordinator(
      geminiSettings: widget.geminiSettings,
      ocr: widget.ocr,
    );
  }

  PendingCapture? _pending;
  bool _busy = false;
  bool _committing = false;
  _SettingsPane? _settingsPane;
  Future<SymbolPack>? _libraryBaseFuture;
  bool _settingsBusy = false;
  bool _showPromote = false;
  bool _promoteBusy = false;
  bool _showQueue = false;
  bool _queueBusy = false;
  int _queueCount = 0;
  List<QueueJob> _queueJobs = const [];
  List<PromoteCandidate> _promoteCandidates = const [];
  LastCommitSummary? _lastCommit;
  final DailyTodoistPlanner _todoistPlanner = DailyTodoistPlanner();
  List<TodoistRetryBatch> _retryBatches = const [];
  bool _retryBusy = false;
  String? _captureStatus;
  bool _mockOcrHintShown = false;
  String? _lastProbePath;
  String? _lastPrintablePath;
  OcrSettings _ocrDraft = const OcrSettings();
  GeminiSettings _geminiDraft = const GeminiSettings();
  BotAgentSettings _botDraft = const BotAgentSettings();
  TodoistSettings _todoistDraft = const TodoistSettings();
  final PaperKitPdf _paperKit = const PaperKitPdf();
  late final BotInboxWriter _botInbox =
      BotInboxWriter(pageIds: widget.pageIds);
  late PromoteService _promote =
      PromoteService.forPack(widget.activePack);
  final List<LinkPick> _recentPages = [
    const LinkPick(
      targetPath: 'permanent/seed-attention',
      displayTitle: 'Attention is a muscle (seed)',
    ),
  ];

  @override
  void initState() {
    super.initState();
    _refreshQueueCount();
    _refreshRetryBatches();
  }

  @override
  void didUpdateWidget(covariant _HomeNavigator oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.vault != widget.vault ||
        oldWidget.activePack != widget.activePack) {
      _pipeline = _buildPipeline(widget.vault, widget.activePack);
      _promote = PromoteService.forPack(widget.activePack);
    }
    if (oldWidget.ocr != widget.ocr ||
        oldWidget.geminiSettings != widget.geminiSettings) {
      _coordinator = _buildCoordinator();
    }
  }

  Future<void> _refreshRetryBatches() async {
    final batches = await widget.todoistRetryStore.read();
    if (!mounted) return;
    setState(() => _retryBatches = batches);
  }

  /// Re-send only the Todoist items that failed earlier.
  Future<void> _retryTodoist() => _replayTodoist(recreate: false);

  /// Recreate updates whose earlier Todoist task was deleted or completed.
  Future<void> _recreateTodoist() => _replayTodoist(recreate: true);

  Future<void> _replayTodoist({required bool recreate}) async {
    if (_retryBusy) return;
    setState(() => _retryBusy = true);
    try {
      final sync = await _resolveDailyTodoistSync();
      if (sync == null) throw const TodoistNotConfiguredException();
      final result =
          recreate ? await sync.recreateMissing() : await sync.retryPending();
      await _refreshRetryBatches();
      if (!mounted) return;
      setState(() => _retryBusy = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            result.hasFailures
                ? '${result.snackbarMessage} — ${result.failureReason}'
                : result.snackbarMessage,
          ),
          backgroundColor:
              result.hasFailures ? MemoryHues.danger : MemoryHues.accent,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _retryBusy = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('${recreate ? 'Recreate' : 'Retry'} failed: $e'),
          backgroundColor: MemoryHues.danger,
        ),
      );
    }
  }

  Future<DailyTodoistPlan> _linkTodoistPlan(
    DailyTodoistPlan plan,
    String pageId,
  ) async {
    final sync = await _resolveDailyTodoistSync();
    if (sync == null) {
      final entries = await widget.todoistLedgerStore.read();
      return LedgerLinker.link(plan, entries, pageId: pageId);
    }
    return sync.linkPlan(plan, pageId: pageId, includeLive: true);
  }

  Future<void> _discardTodoistRetries() async {
    await widget.todoistRetryStore.clear();
    await _refreshRetryBatches();
  }

  Future<void> _refreshQueueCount() async {
    final n = await widget.captureQueue.pendingCount();
    if (!mounted) return;
    setState(() => _queueCount = n);
  }

  Future<void> _openSettings() async {
    final ocr = await widget.ocrSettings.read();
    final bot = await widget.botAgentSettings.read();
    setState(() {
      _ocrDraft = ocr;
      _botDraft = bot;
      _settingsPane = _SettingsPane.hub;
    });
  }

  bool get _botAgentOn => widget.botAgent.enabled;

  String _captureFailureMessage(Object error) {
    if (error is MistralOcrException) return error.readable;
    if (error is GeminiException) return error.readable;
    if (error is FormatException) {
      // jsonDecode offsets ("line 502, character 7") refer to response body,
      // not Flutter source — never show raw FormatException as OCR failure.
      return 'Capture parse failed — Gemini/OCR returned invalid data';
    }
    final s = '$error';
    if (s.contains('FormatException')) {
      return 'Capture parse failed — Gemini/OCR returned invalid data';
    }
    // Release APK without INTERNET (or offline device) surfaces these.
    final lower = s.toLowerCase();
    if (error is SocketException ||
        lower.contains('socketexception') ||
        lower.contains('failed host lookup') ||
        lower.contains('network is unreachable') ||
        lower.contains('connection refused') ||
        lower.contains('connection reset') ||
        lower.contains('clientexception') && lower.contains('connection')) {
      return 'No network — check Wi‑Fi/mobile data and that the app '
          'has Internet permission (reinstall release if needed)';
    }
    return s;
  }

  String _routeReadyMessage(CoordinatedCapture routed) {
    switch (routed.classification) {
      case CaptureClass.diagram:
        return 'Diagram ready — edit labels, type a title, Save → .canvas';
      case CaptureClass.photoOnly:
        return 'Photo-only canvas — type a title, Save';
      case CaptureClass.textPage:
        return 'Text ready — type a title, Save → .md';
    }
  }

  Future<void> _beginCapture(CameraCapture source) async {
    if (_busy) return;
    if (_botAgentOn) {
      await _beginBotInboxCapture(source);
      return;
    }
    final ocrCfg = await widget.ocrSettings.read();
    final geminiCfg = await widget.geminiSettings.read();
    if (!mounted) return;
    setState(() {
      _busy = true;
      _captureStatus = geminiCfg.shouldUseLive
          ? 'Classifying with Gemini Flash…'
          : ocrCfg.shouldUseLive
              ? 'Reading with Mistral…'
              : 'Reading page…';
    });
    if (widget.ocr is ConfigurableOcrClient && !ocrCfg.shouldUseLive) {
      final reason =
          await (widget.ocr as ConfigurableOcrClient).liveBlockedReason();
      if (reason != null && !_mockOcrHintShown && mounted) {
        _mockOcrHintShown = true;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(reason),
            backgroundColor: MemoryHues.recall,
            duration: const Duration(seconds: 4),
          ),
        );
      }
    }
    try {
      final shot = await source.capturePage();
      try {
        final router = SymbolRouter(pack: widget.activePack);
        final chipVisual = router.isVisualSymbol(shot.symbolId);
        if (chipVisual || geminiCfg.shouldUseLive) {
          setState(() {
            _captureStatus =
                chipVisual ? 'Gemini Flash diagram…' : 'Routing capture…';
          });
        }
        // Optional manual OCR crop (not routing). Skip → whole page.
        final prep = await _prepareOcrCapture(
          shot.imageBytes,
          forceDiagram: chipVisual,
        );
        final coordinated = await _coordinator.run(
          imageBytes: prep.bytes,
          extensionHint: shot.imageExtension,
          forcedSymbolId: shot.symbolId.isNotEmpty ? shot.symbolId : null,
          forceDiagram: chipVisual,
          dailyTasks: _isDailyChip(router, shot.symbolId),
        );
        final pageId = widget.pageIds.generate(at: shot.capturedAt.toLocal());
        final meaning = coordinated.meaning;
        // Camera chip wins; else pack visual/canvas fallback; else OCR glyph.
        final RouteResult routed;
        if (shot.symbolId.isNotEmpty) {
          routed = router.routeById(shot.symbolId);
        } else if (coordinated.isDiagram || coordinated.isPhotoOnly) {
          routed = router.routeVisualFallback();
        } else {
          routed = router.route(meaning.detectedGlyph);
        }
        // Personal v2: no auto/suggested [[wikilinks]] — Mitch links in Obsidian.
        final pending = PendingCapture(
          pageId: pageId,
          imageBytes: shot.imageBytes,
          capturedAt: shot.capturedAt,
          meaning: meaning,
          imageExtension: shot.imageExtension,
          symbolId: routed.symbol.id,
          links: const [],
          draftTitleSuggestion: coordinated.draftTitleSuggestion,
          regionFeedback: prep.feedback,
        );
        if (!mounted) return;
        setState(() {
          _pending = pending;
          _busy = false;
          _captureStatus = null;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(_routeReadyMessage(coordinated)),
            backgroundColor: MemoryHues.accent,
            duration: const Duration(seconds: 3),
          ),
        );
      } catch (captureError) {
        final reason = _captureFailureMessage(captureError);
        final forced =
            shot.symbolId.isNotEmpty ? shot.symbolId : null;
        final job = await widget.captureQueue.enqueue(
          imageBytes: shot.imageBytes,
          capturedAt: shot.capturedAt,
          imageExtension: shot.imageExtension,
          forcedSymbolId: forced,
        );
        await widget.captureQueue.markFailed(job.id, reason);
        await _refreshQueueCount();
        if (!mounted) return;
        setState(() {
          _busy = false;
          _captureStatus = null;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('$reason — photo queued'),
            backgroundColor: MemoryHues.recall,
            action: SnackBarAction(
              label: 'Queue',
              textColor: MemoryHues.ink,
              onPressed: _openQueue,
            ),
          ),
        );
      }
    } on CaptureCancelled {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _captureStatus = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _captureStatus = null;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Capture failed: $e'),
          backgroundColor: MemoryHues.danger,
        ),
      );
    }
  }

  /// Bot agent mode: shutter → raw + Gemini typed canvas in inbox (no confirm).
  Future<void> _beginBotInboxCapture(CameraCapture source) async {
    if (_busy) return;
    final folder = widget.botAgent.normalizedInboxFolder;
    final geminiCfg = await widget.geminiSettings.read();
    if (!geminiCfg.shouldUseLive) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Bot canvas needs Gemini live — open Settings → Gemini',
          ),
          backgroundColor: MemoryHues.recall,
          duration: Duration(seconds: 4),
        ),
      );
      return;
    }
    setState(() {
      _busy = true;
      _captureStatus = 'Bot canvas via Gemini…';
      _pending = null;
    });
    GeminiClient? client;
    try {
      final shot = await source.capturePage();
      final prepared = await prepareImageForMistralOcr(
        shot.imageBytes,
        extensionHint: shot.imageExtension,
        maxSide: kVisionMaxImageSide,
      );
      client = GeminiClient(
        apiKey: geminiCfg.apiKey,
        model: geminiCfg.model,
      );
      final rawJson = await client.enhancedBotCanvasJson(
        imageBytes: prepared.bytes,
        mimeType: prepared.mime,
      );
      const parser = ObsidianCanvasFromGemini();
      final draft = parser.parse(rawJson);
      final result = await _botInbox.writeCanvas(
        vault: widget.vault,
        inboxFolder: folder,
        imageBytes: shot.imageBytes,
        capturedAt: shot.capturedAt,
        imageExtension: shot.imageExtension,
        textNodes: draft.textNodes,
        edges: draft.edges,
      );
      if (!mounted) return;
      setState(() {
        _busy = false;
        _captureStatus = null;
        _lastCommit = LastCommitSummary(
          fileName: result.fileName,
          folder: result.folder,
          at: DateTime.now(),
          symbolId: 'bot-inbox',
          glyph: '↓',
        );
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Canvas in ${result.folder}/${result.fileName}'),
          backgroundColor: MemoryHues.accent,
          duration: const Duration(seconds: 3),
        ),
      );
    } on CaptureCancelled {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _captureStatus = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _captureStatus = null;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Bot canvas failed: ${_captureFailureMessage(e)}'),
          backgroundColor: MemoryHues.danger,
        ),
      );
    } finally {
      client?.close();
    }
  }

  Future<void> _openQueue() async {
    if (_botAgentOn) return;
    setState(() => _queueBusy = true);
    try {
      final jobs = await widget.captureQueue.list();
      if (!mounted) return;
      setState(() {
        _queueJobs = jobs;
        _queueCount = jobs.length;
        _showQueue = true;
        _queueBusy = false;
        _settingsPane = null;
        _showPromote = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _queueBusy = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Queue open failed: $e'),
          backgroundColor: MemoryHues.danger,
        ),
      );
    }
  }

  /// Optional manual OCR region after shutter (text path).
  ///
  /// "Use whole page" / dismiss → full-page OCR. Vault still stores the full
  /// [imageBytes] capture (overlays are UI-only).
  Future<({Uint8List bytes, CaptureRegionFeedback feedback})>
      _prepareOcrCapture(
    Uint8List imageBytes, {
    required bool forceDiagram,
  }) async {
    if (forceDiagram) {
      return (bytes: imageBytes, feedback: CaptureRegionFeedback.diagramSkip);
    }
    if (!mounted) {
      return (bytes: imageBytes, feedback: const CaptureRegionFeedback());
    }
    setState(() => _captureStatus = 'Frame note region…');
    final chosen = await Navigator.of(context).push<PageRegion?>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => ManualRegionShell(imageBytes: imageBytes),
      ),
    );
    if (!mounted) {
      return (bytes: imageBytes, feedback: const CaptureRegionFeedback());
    }
    if (chosen == null) {
      return (bytes: imageBytes, feedback: const CaptureRegionFeedback());
    }

    final cropped = const ImageCrop().cropNorm(
      imageBytes,
      bbox: chosen.bbox,
    );
    return (
      bytes: cropped ?? imageBytes,
      feedback: CaptureRegionFeedback(ocrRegion: chosen),
    );
  }

  /// Retry through [CaptureCoordinator] (same path as live capture).
  ///
  static bool _isDailyChip(SymbolRouter router, String? symbolId) {
    if (symbolId == null || symbolId.isEmpty) return false;
    if (router.pack.byId(symbolId) == null) return false;
    return router.routeById(symbolId).isDailyTasks;
  }

  /// Preserves [QueueJob.forcedSymbolId] so △ never OCR-first on retry.
  Future<void> _retryQueuedCapture(QueueJob job) async {
    setState(() => _queueBusy = true);
    try {
      final bytes = await widget.captureQueue.readImage(job.id);
      final forced = job.forcedSymbolId;
      final router = SymbolRouter(pack: widget.activePack);
      final chipVisual = router.isVisualSymbol(forced);
      final prep = await _prepareOcrCapture(
        bytes,
        forceDiagram: chipVisual,
      );
      final coordinated = await _coordinator.run(
        imageBytes: prep.bytes,
        extensionHint: job.imageExtension,
        forcedSymbolId: forced,
        forceDiagram: chipVisual,
        dailyTasks: _isDailyChip(router, forced),
      );
      final pageId = widget.pageIds.generate(at: job.capturedAt.toLocal());
      final meaning = coordinated.meaning;
      final RouteResult routed;
      if (forced != null && forced.isNotEmpty) {
        routed = router.routeById(forced);
      } else if (coordinated.isDiagram || coordinated.isPhotoOnly) {
        routed = router.routeVisualFallback();
      } else {
        routed = router.route(meaning.detectedGlyph);
      }
      final pending = PendingCapture(
        pageId: pageId,
        imageBytes: bytes,
        capturedAt: job.capturedAt,
        meaning: meaning,
        imageExtension: job.imageExtension,
        symbolId: routed.symbol.id,
        links: const [],
        draftTitleSuggestion: coordinated.draftTitleSuggestion,
        regionFeedback: prep.feedback,
      );
      await widget.captureQueue.markDone(job.id);
      final jobs = await widget.captureQueue.list();
      if (!mounted) return;
      setState(() {
        _pending = pending;
        _showQueue = false;
        _queueJobs = jobs;
        _queueCount = jobs.length;
        _queueBusy = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(_routeReadyMessage(coordinated)),
          backgroundColor: MemoryHues.accent,
          duration: const Duration(seconds: 3),
        ),
      );
    } catch (e) {
      final reason = _captureFailureMessage(e);
      await widget.captureQueue.markFailed(job.id, reason);
      final jobs = await widget.captureQueue.list();
      if (!mounted) return;
      setState(() {
        _queueJobs = jobs;
        _queueCount = jobs.length;
        _queueBusy = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Retry failed: $reason'),
          backgroundColor: MemoryHues.danger,
        ),
      );
    }
  }

  Future<void> _inboxOnlyQueued(QueueJob job) async {
    setState(() => _queueBusy = true);
    try {
      final bytes = await widget.captureQueue.readImage(job.id);
      final pageId = widget.pageIds.generate(at: job.capturedAt.toLocal());
      final capture = inboxOnlyCapture(
        pageId: pageId,
        imageBytes: bytes,
        capturedAt: job.capturedAt,
        imageExtension: job.imageExtension,
      );
      final result = await commitInboxOnly(
        pipeline: _pipeline,
        capture: capture,
      );
      await widget.captureQueue.markDone(job.id);
      final jobs = await widget.captureQueue.list();
      if (!mounted) return;
      final summary = lastCommitSummaryFromResult(
        result: result,
        pack: widget.activePack,
        symbolId: result.symbolId,
      );
      setState(() {
        _queueJobs = jobs;
        _queueCount = jobs.length;
        _queueBusy = false;
        _lastCommit = summary;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Saved ${summary.fileName} in ${summary.folderLabel}',
          ),
          backgroundColor: MemoryHues.accent,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _queueBusy = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Inbox-only failed: $e'),
          backgroundColor: MemoryHues.danger,
        ),
      );
    }
  }

  Future<void> _discardQueued(QueueJob job) async {
    setState(() => _queueBusy = true);
    try {
      await widget.captureQueue.remove(job.id);
      final jobs = await widget.captureQueue.list();
      if (!mounted) return;
      setState(() {
        _queueJobs = jobs;
        _queueCount = jobs.length;
        _queueBusy = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _queueBusy = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Discard failed: $e'),
          backgroundColor: MemoryHues.danger,
        ),
      );
    }
  }

  Future<void> _commit({
    required String symbolId,
    required String title,
    required String noteBody,
    required List<LinkPick> links,
    bool inkGhost = true,
    List<OcrRegion>? regions,
    DailyTodoistPlan? todoistPlan,
  }) async {
    final pending = _pending;
    if (pending == null || _committing) return;
    setState(() => _committing = true);
    try {
      final result = await _pipeline.commit(
        CommitInput(
          capture: pending,
          symbolId: symbolId,
          title: title,
          noteBody: noteBody,
          links: links,
          inkGhost: inkGhost,
          regions: regions,
          todoistPlan: todoistPlan,
          // Daily · pages: pass confirm body as structured markdown — do not
          // split every line into a forced checkbox list.
          dailyMarkdown: symbolId == 'daily-tasks' ? noteBody : null,
        ),
      );

      if (result.notePath != null) {
        _recentPages.insert(
          0,
          LinkPick(
            targetPath: result.notePath!,
            displayTitle: title,
          ),
        );
      }

      final summary = lastCommitSummaryFromResult(
        result: result,
        pack: widget.activePack,
        symbolId: symbolId,
      );

      if (!mounted) return;
      setState(() {
        _pending = null;
        _committing = false;
        _lastCommit = summary;
      });
      final sync = result.todoistSync;
      if (sync != null && sync.hasFailures) {
        await _refreshRetryBatches();
      }
      if (!mounted) return;
      final snackText = sync != null
          ? (sync.hasFailures
              ? '${sync.snackbarMessage} — ${sync.failureReason}'
              : sync.snackbarMessage)
          : 'Saved ${summary.fileName} in ${summary.folderLabel}';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(snackText),
          duration: sync != null && sync.hasFailures
              ? const Duration(seconds: 8)
              : const Duration(seconds: 4),
          backgroundColor: sync != null && (sync.hasUnmatched || sync.hasFailures)
              ? MemoryHues.danger
              : MemoryHues.accent,
          action: sync != null && sync.hasFailures
              ? SnackBarAction(
                  label: sync.hasRetryable ? 'Retry failed' : 'Recreate',
                  textColor: MemoryHues.paperElevated,
                  onPressed: sync.hasRetryable ? _retryTodoist : _recreateTodoist,
                )
              : sync != null && sync.hasUnmatched
              ? SnackBarAction(
                  label: 'View',
                  textColor: MemoryHues.paperElevated,
                  onPressed: () async {
                    final t = await widget.todoistSettings.read();
                    if (!mounted) return;
                    setState(() {
                      _todoistDraft = t;
                      _settingsPane = _SettingsPane.todoist;
                    });
                  },
                )
              : null,
        ),
      );
    } on VaultNameCollisionException catch (e) {
      if (!mounted) return;
      setState(() => _committing = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(e.readable),
          backgroundColor: MemoryHues.danger,
          duration: const Duration(seconds: 4),
        ),
      );
    } on TodoistNotConfiguredException catch (e) {
      if (!mounted) return;
      setState(() => _committing = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(e.message),
          backgroundColor: MemoryHues.danger,
          action: SnackBarAction(
            label: 'Settings',
            textColor: MemoryHues.paperElevated,
            onPressed: () async {
              final t = await widget.todoistSettings.read();
              if (!mounted) return;
              setState(() {
                _todoistDraft = t;
                _settingsPane = _SettingsPane.todoist;
              });
            },
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _committing = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Commit failed: $e'),
          backgroundColor: MemoryHues.danger,
        ),
      );
    }
  }

  Future<void> _chooseVaultFolder() async {
    setState(() => _settingsBusy = true);
    try {
      final String? rootRef;
      if (Platform.isAndroid) {
        // Durable tree grant — writable while Obsidian keeps the vault open.
        // Do not use FilePicker.getDirectoryPath (raw /storage/… → errno 13).
        final picked = await widget.safDocuments.pickDirectory(
          writePermission: true,
          persistablePermission: true,
        );
        rootRef = picked?.uri;
      } else {
        // Desktop needs a plain path here; pickDirectory returns a Uri.
        // ignore: deprecated_member_use
        rootRef = await FilePicker.getDirectoryPath(
          dialogTitle: 'Choose Obsidian vault folder',
        );
      }
      if (rootRef == null) {
        if (!mounted) return;
        setState(() => _settingsBusy = false);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Folder pick cancelled.'),
          ),
        );
        return;
      }
      await widget.onVaultRootChanged(rootRef);
      if (!mounted) return;
      setState(() {
        _settingsBusy = false;
        _lastProbePath = null;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Vault folder ready. Obsidian can stay open.'),
          backgroundColor: MemoryHues.accent,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _settingsBusy = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(vaultPickFailedMessage(e)),
          backgroundColor: MemoryHues.danger,
        ),
      );
    }
  }

  Future<void> _writeProbe() async {
    setState(() => _settingsBusy = true);
    try {
      final path = await writeVaultProbe(widget.vault);
      if (!mounted) return;
      setState(() {
        _settingsBusy = false;
        _lastProbePath = path;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _settingsBusy = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Probe failed: $e'),
          backgroundColor: MemoryHues.danger,
        ),
      );
    }
  }

  Future<void> _openPromote() async {
    if (_botAgentOn) return;
    setState(() => _promoteBusy = true);
    try {
      final list = await _promote.listFleeting(widget.vault);
      if (!mounted) return;
      setState(() {
        _promoteCandidates = list;
        _showPromote = true;
        _promoteBusy = false;
        _settingsPane = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _promoteBusy = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Promote list failed: $e'),
          backgroundColor: MemoryHues.danger,
        ),
      );
    }
  }

  Future<void> _runPromote({
    required PromoteCandidate source,
    required String title,
    required String ownWords,
    required bool keepOcrShallow,
  }) async {
    setState(() => _promoteBusy = true);
    try {
      final result = await _promote.promote(
        vault: widget.vault,
        source: source,
        title: title,
        ownWords: ownWords,
        keepOcrShallow: keepOcrShallow,
      );
      _recentPages.insert(
        0,
        LinkPick(
          targetPath: result.permanentPath,
          displayTitle: title,
        ),
      );
      final list = await _promote.listFleeting(widget.vault);
      if (!mounted) return;
      final path = result.permanentPath;
      final sym = widget.activePack.byId('permanent');
      setState(() {
        _promoteCandidates = list;
        _promoteBusy = false;
        _lastCommit = LastCommitSummary(
          fileName: p.basename(path),
          folder: p.dirname(path),
          at: DateTime.now(),
          symbolId: 'permanent',
          glyph: sym?.primaryGlyph ?? '◇',
        );
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Saved ${p.basename(path)} in ${p.dirname(path)}',
          ),
          backgroundColor: MemoryHues.recall,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _promoteBusy = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('$e'),
          backgroundColor: MemoryHues.danger,
        ),
      );
    }
  }

  /// App-private printables only — never `symbol-journal/` inside the vault.
  Future<String> _writePrintablePdf(String fileName, Uint8List bytes) async {
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(docs.path, 'printables'));
    await dir.create(recursive: true);
    final file = File(p.join(dir.path, fileName));
    await file.writeAsBytes(bytes, flush: true);
    return file.path;
  }

  Future<void> _writeLegendPdf() async {
    setState(() => _settingsBusy = true);
    try {
      final bytes = await _paperKit.buildLegend(pack: widget.activePack);
      final stamp = DateTime.now()
          .toUtc()
          .toIso8601String()
          .replaceAll(':', '')
          .replaceAll('-', '')
          .substring(0, 15);
      final path = await _writePrintablePdf(
        '$stamp-legend-${widget.activePack.id}.pdf',
        bytes,
      );
      if (!mounted) return;
      setState(() {
        _settingsBusy = false;
        _lastPrintablePath = path;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Saved legend PDF (app files, not vault)'),
          backgroundColor: MemoryHues.accent,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _settingsBusy = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Legend PDF failed: $e'),
          backgroundColor: MemoryHues.danger,
        ),
      );
    }
  }

  Future<void> _writeHueDotPdf() async {
    setState(() => _settingsBusy = true);
    try {
      final codes = HueCode().batch(12);
      final bytes = await _paperKit.buildHueDotSheet(codes: codes);
      final stamp = DateTime.now()
          .toUtc()
          .toIso8601String()
          .replaceAll(':', '')
          .replaceAll('-', '')
          .substring(0, 15);
      final path = await _writePrintablePdf(
        '$stamp-hue-dots.pdf',
        bytes,
      );
      if (!mounted) return;
      setState(() {
        _settingsBusy = false;
        _lastPrintablePath = path;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Saved hue-dot PDF (app files, not vault)'),
          backgroundColor: MemoryHues.accent,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _settingsBusy = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Hue-dot PDF failed: $e'),
          backgroundColor: MemoryHues.danger,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_showPromote) {
      return PromoteShell(
        candidates: _promoteCandidates,
        busy: _promoteBusy,
        onBack: () => setState(() => _showPromote = false),
        onPromote: _runPromote,
      );
    }

    if (_showQueue) {
      return QueueShell(
        jobs: _queueJobs,
        busy: _queueBusy,
        onBack: () => setState(() => _showQueue = false),
        onRetryOcr: _retryQueuedCapture,
        onInboxOnly: _inboxOnlyQueued,
        onDiscard: _discardQueued,
      );
    }

    final pane = _settingsPane;
    if (pane != null) {
      switch (pane) {
        case _SettingsPane.hub:
          return SettingsHubShell(
            vaultLabel: widget.vaultLabel,
            ocrModeLabel: widget.ocrModeLabel,
            geminiModeLabel: widget.geminiModeLabel,
            todoistLabel: widget.todoistLabel,
            packLabel: widget.activePack.displayName,
            botAgentEnabled: widget.botAgent.enabled,
            botAgentLabel: widget.botAgentLabel,
            onBack: () => setState(() => _settingsPane = null),
            onOpenGuide: () =>
                setState(() => _settingsPane = _SettingsPane.guide),
            onOpenVault: () =>
                setState(() => _settingsPane = _SettingsPane.vault),
            onOpenBotAgent: () async {
              final bot = await widget.botAgentSettings.read();
              setState(() {
                _botDraft = bot;
                _settingsPane = _SettingsPane.botAgent;
              });
            },
            onOpenOcr: () async {
              final ocr = await widget.ocrSettings.read();
              setState(() {
                _ocrDraft = ocr;
                _settingsPane = _SettingsPane.ocr;
              });
            },
            onOpenGemini: () async {
              final g = await widget.geminiSettings.read();
              setState(() {
                _geminiDraft = g;
                _settingsPane = _SettingsPane.gemini;
              });
            },
            onOpenTodoist: () async {
              final t = await widget.todoistSettings.read();
              setState(() {
                _todoistDraft = t;
                _settingsPane = _SettingsPane.todoist;
              });
            },
            onOpenSymbols: () =>
                setState(() => _settingsPane = _SettingsPane.symbols),
            onOpenPaperKit: () =>
                setState(() => _settingsPane = _SettingsPane.paperKit),
            onOpenPromote: () {
              setState(() => _settingsPane = null);
              _openPromote();
            },
          );
        case _SettingsPane.guide:
          return HowToGuideShell(
            onBack: () => setState(() => _settingsPane = _SettingsPane.hub),
          );
        case _SettingsPane.botAgent:
          return BotAgentSettingsShell(
            initial: _botDraft,
            onBack: () => setState(() => _settingsPane = _SettingsPane.hub),
            onSave: (settings) async {
              await widget.botAgentSettings.write(settings);
              await widget.onBotAgentSettingsChanged();
              if (!mounted) return;
              setState(() {
                _botDraft = settings;
                if (settings.enabled) {
                  _pending = null;
                }
                _settingsPane = _SettingsPane.hub;
              });
            },
          );
        case _SettingsPane.vault:
          return VaultSettingsShell(
            vaultRootLabel: widget.vaultLabel,
            busy: _settingsBusy,
            lastProbePath: _lastProbePath,
            onBack: () => setState(() => _settingsPane = _SettingsPane.hub),
            onChooseFolder: _chooseVaultFolder,
            onWriteTestNote: _writeProbe,
            onUseDefault: () async {
              final messenger = ScaffoldMessenger.of(context);
              setState(() => _settingsBusy = true);
              try {
                await widget.onUseDefaultVault();
                if (!mounted) return;
                setState(() {
                  _settingsBusy = false;
                  _lastProbePath = null;
                });
              } catch (e) {
                if (!mounted) return;
                setState(() => _settingsBusy = false);
                messenger.showSnackBar(
                  SnackBar(
                    content: Text(vaultPickFailedMessage(e)),
                    backgroundColor: MemoryHues.danger,
                  ),
                );
              }
            },
          );
        case _SettingsPane.ocr:
          return OcrSettingsShell(
            initial: _ocrDraft,
            onBack: () => setState(() => _settingsPane = _SettingsPane.hub),
            onSave: (settings) async {
              await widget.ocrSettings.write(settings);
              await widget.onOcrSettingsChanged();
              setState(() => _ocrDraft = settings);
            },
            onVerifyKey: widget.ocr is ConfigurableOcrClient
                ? (widget.ocr as ConfigurableOcrClient).verifyLiveKey
                : (key) => MistralOcrClient(apiKey: key).verifyConnection(),
          );
        case _SettingsPane.gemini:
          return GeminiSettingsShell(
            initial: _geminiDraft,
            onBack: () => setState(() => _settingsPane = _SettingsPane.hub),
            onSave: (settings) async {
              await widget.geminiSettings.write(settings);
              await widget.onGeminiSettingsChanged();
              setState(() => _geminiDraft = settings);
            },
            onVerifyKey: (key, model) => GeminiClient(
              apiKey: key,
              model: model,
            ).verifyConnection(),
          );
        case _SettingsPane.todoist:
          return TodoistSettingsShell(
            initial: _todoistDraft,
            unmatchedStore: widget.unmatchedDoneStore,
            onBack: () => setState(() => _settingsPane = _SettingsPane.hub),
            onSave: (settings) async {
              await widget.todoistSettings.write(settings);
              await widget.onTodoistSettingsChanged();
              setState(() => _todoistDraft = settings);
            },
            onVerifyToken: (token) =>
                TodoistClient(apiToken: token).verifyConnection(),
          );
        case _SettingsPane.symbols:
          return SymbolsSettingsShell(
            packs: widget.availablePacks,
            activePackId: widget.activePack.id,
            busy: _settingsBusy,
            onBack: () => setState(() => _settingsPane = _SettingsPane.hub),
            onOpenLibrary: () => setState(() {
                  _libraryBaseFuture =
                      widget.loadBasePack(widget.activePack.id);
                  _settingsPane = _SettingsPane.library;
                }),
            onOpenFolders: () =>
                setState(() => _settingsPane = _SettingsPane.folders),
            onRestoreDefaults: () async {
              final messenger = ScaffoldMessenger.of(context);
              setState(() => _settingsBusy = true);
              await widget.onRestoreRemovedDefaults();
              if (!mounted) return;
              setState(() => _settingsBusy = false);
              messenger.showSnackBar(
                const SnackBar(
                  content: Text('Removed defaults restored'),
                  backgroundColor: MemoryHues.accent,
                ),
              );
            },
            onSelect: (pack) async {
              setState(() => _settingsBusy = true);
              await widget.onSelectPack(pack);
              if (!mounted) return;
              setState(() => _settingsBusy = false);
            },
          );
        case _SettingsPane.folders:
          return FolderMapShell(
            pack: widget.activePack,
            busy: _settingsBusy,
            onBack: () => setState(() => _settingsPane = _SettingsPane.symbols),
            onSave: (pack) async {
              setState(() => _settingsBusy = true);
              await widget.onSavePackEdits(pack);
              if (!mounted) return;
              setState(() {
                _settingsBusy = false;
                _settingsPane = _SettingsPane.symbols;
              });
              _pipeline = _buildPipeline(widget.vault, pack);
            },
          );
        case _SettingsPane.library:
          return FutureBuilder<SymbolPack>(
            future: _libraryBaseFuture ??=
                widget.loadBasePack(widget.activePack.id),
            builder: (context, snap) {
              if (!snap.hasData) {
                return const Scaffold(
                  backgroundColor: MemoryHues.paper,
                  body: Center(child: CircularProgressIndicator()),
                );
              }
              final base = snap.data!;
              return LibraryEditorShell(
                pack: widget.activePack,
                basePack: base,
                busy: _settingsBusy,
                onBack: () =>
                    setState(() => _settingsPane = _SettingsPane.symbols),
                onSave: (pack) async {
                  final messenger = ScaffoldMessenger.of(context);
                  setState(() => _settingsBusy = true);
                  // Additive extras on the active pack (prefs-only).
                  if (pack.id == PackEditor.customPackId) {
                    await widget.onSaveCustomPack(pack);
                  } else {
                    await widget.onSavePackEdits(pack);
                  }
                  if (!mounted) return;
                  setState(() {
                    _settingsBusy = false;
                    _settingsPane = _SettingsPane.symbols;
                  });
                  _pipeline = _buildPipeline(widget.vault, pack);
                  messenger.showSnackBar(
                    SnackBar(
                      content: Text(
                        'Saved ${pack.displayName} '
                        '(${pack.symbols.length} symbols)',
                      ),
                      backgroundColor: MemoryHues.accent,
                    ),
                  );
                },
              );
            },
          );
        case _SettingsPane.paperKit:
          return PaperKitShell(
            packLabel: widget.activePack.displayName,
            busy: _settingsBusy,
            lastWritePath: _lastPrintablePath,
            onBack: () => setState(() => _settingsPane = _SettingsPane.hub),
            onWriteLegend: _writeLegendPdf,
            onWriteHueDots: _writeHueDotPdf,
          );
      }
    }

    final pending = _pending;
    if (pending != null) {
      return ConfirmShell(
        capture: pending,
        pack: widget.activePack,
        linkCandidates: const [],
        committing: _committing,
        onCancel: _committing ? null : () => setState(() => _pending = null),
        onCommit: _commit,
        todoistPlanner: _todoistPlanner,
        todoistLinker: _linkTodoistPlan,
        onSendTodoist: ({
          required title,
          required noteBody,
          required regions,
          required plan,
        }) =>
            _commit(
              symbolId: 'daily-tasks',
              title: title,
              noteBody: noteBody,
              links: const [],
              regions: regions,
              todoistPlan: plan,
            ),
      );
    }
    final botOn = _botAgentOn;
    return CaptureShell(
      busy: _busy || _promoteBusy || _queueBusy,
      botAgentMode: botOn,
      vaultLabel: botOn
          ? '${widget.vaultLabel} · canvas ${widget.botAgent.normalizedInboxFolder}'
          : '${widget.vaultLabel} · ${widget.ocrModeLabel} · ${widget.activePack.displayName}',
      shutterHint: widget.shutterHint,
      lastCommit: _lastCommit,
      todoistRetryBatches: _retryBatches,
      todoistRetryBusy: _retryBusy,
      onRetryTodoist: _retryTodoist,
      onDiscardTodoist: _discardTodoistRetries,
      onRecreateTodoist: _recreateTodoist,
      statusMessage: _captureStatus,
      queueCount: _queueCount,
      onShutter: () => _beginCapture(widget.shutterCamera),
      onPickImage: () => _beginCapture(widget.filePickCamera),
      onOpenSettings: _openSettings,
      onOpenPromote: _openPromote,
      onOpenQueue: _openQueue,
    );
  }
}
