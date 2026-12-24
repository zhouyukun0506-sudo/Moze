/// Unified, versioned Intelligence UI 2.0 Protocol definitions & registry.
///
/// Replaces sprawling ad-hoc kind switches with declarative capability and
/// schema descriptors while remaining 100% backwards-compatible with v1
/// `intelligence-ui`, `answer`, and legacy widget-tree payloads.
library;

const int kIuiMaxProtocolVersion = 2;
const int kIuiMaxBlocks = 64;
const int kIuiMaxLoopItems = 64;
const int kIuiMaxExprLength = 512;
const int kIuiMaxAstDepth = 16;
const int kIuiMaxAstNodes = 64;
const int kIuiMaxEvalSteps = 256;
const int kIuiMaxNestingDepth = 12;

enum IuiProvenance {
  real,
  estimated,
  simulated,
  inferred,
  unknown;

  static IuiProvenance parse(Object? raw) {
    final s = '${raw ?? ''}'.trim().toLowerCase();
    return switch (s) {
      'real' || 'confirmed' || 'live' || 'applied' || 'booked' => real,
      'estimated' || 'estimate' || 'suggested' || 'draft' || 'preview' => estimated,
      'simulated' || 'sample' || 'demo' || 'mock' => simulated,
      'inferred' || 'model' => inferred,
      _ => unknown,
    };
  }

  String get wire => name;
}

enum IuiDiagnosticSeverity { info, warning, error }

class IuiDiagnostic {
  const IuiDiagnostic({
    required this.severity,
    required this.code,
    required this.path,
    required this.message,
  });

  final IuiDiagnosticSeverity severity;
  final String code;
  final String path;
  final String message;

  Map<String, Object?> toJson() => {
        'severity': severity.name,
        'code': code,
        'path': path,
        'message': message,
      };
}

/// Capabilities advertised by the rendering surface for safe downgrade/negotiation.
class IuiClientCapabilities {
  const IuiClientCapabilities({
    this.protocolVersion = kIuiMaxProtocolVersion,
    this.platform = 'flutter',
    this.supportsHtmlSandbox = false,
    this.supports3dCanvas = true,
    this.supportsAnimation = true,
    this.supportsTimers = true,
    this.readOnly = false,
    this.pairedPhone = false,
    this.maxBlocks = kIuiMaxBlocks,
    this.maxTableCells = 2048,
    this.maxSeriesPoints = 512,
    this.maxCanvasPrimitives = 128,
  });

  static const IuiClientCapabilities paired = IuiClientCapabilities(
    supportsHtmlSandbox: false,
    supports3dCanvas: true,
    supportsAnimation: false,
    supportsTimers: false,
    pairedPhone: true,
    maxBlocks: 48,
    maxTableCells: 512,
    maxSeriesPoints: 256,
    maxCanvasPrimitives: 96,
  );

  final int protocolVersion;
  final String platform;
  final bool supportsHtmlSandbox;
  final bool supports3dCanvas;
  final bool supportsAnimation;
  final bool supportsTimers;
  final bool readOnly;
  final bool pairedPhone;
  final int maxBlocks;
  final int maxTableCells;
  final int maxSeriesPoints;
  final int maxCanvasPrimitives;

  bool has(String capability) => switch (capability) {
        'html' => supportsHtmlSandbox,
        '3d' => supports3dCanvas,
        'animation' => supportsAnimation,
        'timer' => supportsTimers,
        'interactive' => !readOnly,
        'external' => !pairedPhone && !readOnly,
        _ => true,
      };
}

class IuiKindDescriptor {
  const IuiKindDescriptor({
    required this.kind,
    required this.category,
    this.minVersion = 1,
    this.aliases = const [],
    this.requiredFields = const [],
    this.capabilities = const [],
    this.persisted = false,
    this.mutatingAction = false,
    this.supportsFlowBlock = false,
    this.fallbackKind,
  });

  final String kind;
  final String category;
  final int minVersion;
  final List<String> aliases;
  final List<String> requiredFields;
  final List<String> capabilities;
  final bool persisted;
  final bool mutatingAction;
  final bool supportsFlowBlock;
  final String? fallbackKind;
}

/// Central declarative registry for every Intelligence UI 1.0 + 2.0 format.
abstract final class IuiRegistry {
  static const List<IuiKindDescriptor> descriptors = [
    // Core composition & editorial
    IuiKindDescriptor(
      kind: 'answer',
      category: 'core',
      aliases: ['flow', 'document-flow'],
      requiredFields: ['blocks'],
      persisted: true,
    ),
    IuiKindDescriptor(kind: 'text', category: 'editorial', aliases: ['markdown', 'note', 'prose'], supportsFlowBlock: true),
    IuiKindDescriptor(kind: 'heading', category: 'editorial', minVersion: 2, supportsFlowBlock: true),
    IuiKindDescriptor(kind: 'inline-var', category: 'editorial', minVersion: 2, supportsFlowBlock: true),
    IuiKindDescriptor(kind: 'glossary', category: 'editorial', minVersion: 2, aliases: ['terms', 'definitions'], supportsFlowBlock: true),
    IuiKindDescriptor(kind: 'callout', category: 'editorial', minVersion: 2, aliases: ['annotate', 'highlight', 'note-rail'], supportsFlowBlock: true),
    IuiKindDescriptor(kind: 'toc', category: 'editorial', minVersion: 2, aliases: ['outline', 'contents'], supportsFlowBlock: true),
    IuiKindDescriptor(kind: 'bilingual', category: 'editorial', minVersion: 2, aliases: ['translation', 'parallel-text'], supportsFlowBlock: true),
    IuiKindDescriptor(kind: 'revision', category: 'editorial', minVersion: 2, aliases: ['text-diff'], supportsFlowBlock: true),
    IuiKindDescriptor(kind: 'editable-snippet', category: 'editorial', minVersion: 2, aliases: ['draft-edit', 'snippet-edit'], persisted: true, supportsFlowBlock: true),
    IuiKindDescriptor(kind: 'ask-followup', category: 'editorial', minVersion: 2, aliases: ['follow-up-chips', 'quick-ask'], supportsFlowBlock: true),

    // Data & Scientific Visualization
    IuiKindDescriptor(kind: 'chart', category: 'data', aliases: ['graph', 'plot', 'bar', 'line', 'area', 'pie', 'donut', 'scatter'], supportsFlowBlock: true),
    IuiKindDescriptor(kind: 'radar', category: 'data', minVersion: 2, aliases: ['radar-chart', 'spider'], supportsFlowBlock: true),
    IuiKindDescriptor(kind: 'heatmap', category: 'data', minVersion: 2, aliases: ['heat-map', 'matrix'], supportsFlowBlock: true),
    IuiKindDescriptor(kind: 'box-plot', category: 'data', minVersion: 2, aliases: ['boxplot', 'distribution'], supportsFlowBlock: true),
    IuiKindDescriptor(kind: 'waterfall', category: 'data', minVersion: 2, aliases: ['waterfall-chart', 'bridge'], supportsFlowBlock: true),
    IuiKindDescriptor(kind: 'treemap', category: 'data', minVersion: 2, aliases: ['tree-map'], supportsFlowBlock: true),
    IuiKindDescriptor(kind: 'sankey', category: 'data', minVersion: 2, aliases: ['sankey-diagram', 'flow-weights'], supportsFlowBlock: true),
    IuiKindDescriptor(kind: 'gantt', category: 'data', minVersion: 2, aliases: ['project-timeline', 'milestones'], supportsFlowBlock: true),
    IuiKindDescriptor(kind: 'calendar-heatmap', category: 'data', minVersion: 2, aliases: ['activity-grid', 'streak-map'], supportsFlowBlock: true),
    IuiKindDescriptor(kind: 'table', category: 'data', aliases: ['grid'], supportsFlowBlock: true),
    IuiKindDescriptor(kind: 'diagram', category: 'data', aliases: ['flowchart', 'causal', 'process'], supportsFlowBlock: true),
    IuiKindDescriptor(kind: 'function', category: 'science', aliases: ['function-plot', 'curve', 'curves', 'math-plot', 'parabola'], supportsFlowBlock: true),
    IuiKindDescriptor(kind: 'parametric', category: 'science', minVersion: 2, aliases: ['parametric-curve', 'polar', 'polar-plot'], supportsFlowBlock: true),
    IuiKindDescriptor(kind: 'surface-3d', category: 'science', minVersion: 2, aliases: ['plot-3d', '3d-surface', 'geometry-3d'], capabilities: ['3d'], fallbackKind: 'function', supportsFlowBlock: true),
    IuiKindDescriptor(kind: 'visual', category: 'science', aliases: ['figure', 'geometry', 'vector', 'forces', 'number-line', 'interval', 'inequality', 'integral'], supportsFlowBlock: true),
    IuiKindDescriptor(kind: 'schematic', category: 'science', minVersion: 2, aliases: ['circuit', 'optics', 'mechanics', 'physics-sim'], supportsFlowBlock: true),
    IuiKindDescriptor(kind: 'canvas', category: 'science', minVersion: 2, aliases: ['svg-lite', 'drawing', 'declarative-graphic'], supportsFlowBlock: true),
    IuiKindDescriptor(kind: 'animator', category: 'science', minVersion: 2, aliases: ['playback', 'simulation', 'wave-sim'], capabilities: ['animation'], fallbackKind: 'function', supportsFlowBlock: true),

    // Personal Life & Schedule
    IuiKindDescriptor(kind: 'agenda', category: 'life', aliases: ['schedule', 'day-plan', 'daily-timeline'], persisted: true),
    IuiKindDescriptor(kind: 'week-plan', category: 'life', minVersion: 2, aliases: ['weekly-plan', 'month-calendar', 'calendar-grid']),
    IuiKindDescriptor(kind: 'tasks', category: 'life', aliases: ['checklist', 'todo', 'todos'], persisted: true),
    IuiKindDescriptor(kind: 'habit-tracker', category: 'life', minVersion: 2, aliases: ['habits', 'streak'], persisted: true),
    IuiKindDescriptor(kind: 'weather', category: 'facts', aliases: ['forecast']),
    IuiKindDescriptor(kind: 'weather-compare', category: 'life', minVersion: 2, aliases: ['multi-city-weather']),
    IuiKindDescriptor(kind: 'itinerary', category: 'life', aliases: ['trip', 'route', 'transit', 'journey']),
    IuiKindDescriptor(kind: 'map', category: 'life', aliases: ['places', 'location', 'locations', 'route-map']),
    IuiKindDescriptor(kind: 'booking', category: 'life', minVersion: 2, aliases: ['flights', 'hotels', 'rail-compare', 'travel-compare']),
    IuiKindDescriptor(kind: 'budget', category: 'life', aliases: ['expense', 'expenses', 'spending', 'bill-split', 'split-bill']),
    IuiKindDescriptor(kind: 'recipe', category: 'life', minVersion: 2, aliases: ['cooking', 'ingredients'], persisted: true),
    IuiKindDescriptor(kind: 'shopping', category: 'facts', aliases: ['products']),
    IuiKindDescriptor(kind: 'restaurant', category: 'facts', aliases: ['dining', 'places-to-eat']),
    IuiKindDescriptor(kind: 'decision', category: 'life', aliases: ['options', 'pros-cons', 'tradeoff', 'weighted-decision']),
    IuiKindDescriptor(kind: 'goal-review', category: 'life', minVersion: 2, aliases: ['goals', 'retrospective', 'okr'], persisted: true),

    // Domain facts
    IuiKindDescriptor(kind: 'finance', category: 'facts', aliases: ['portfolio', 'savings']),
    IuiKindDescriptor(kind: 'sports', category: 'facts', aliases: ['scoreboard', 'scores']),

    // Office & Productivity
    IuiKindDescriptor(kind: 'writing', category: 'office', aliases: ['document', 'essay']),
    IuiKindDescriptor(kind: 'email-draft', category: 'office', minVersion: 2, aliases: ['mail-draft', 'reply-draft'], mutatingAction: true),
    IuiKindDescriptor(kind: 'file-preview', category: 'office', minVersion: 2, aliases: ['doc-preview']),
    IuiKindDescriptor(kind: 'doc-review', category: 'office', minVersion: 2, aliases: ['document-review', 'redline'], persisted: true),
    IuiKindDescriptor(kind: 'spreadsheet', category: 'office', minVersion: 2, aliases: ['sheet', 'calc-table', 'editable-table'], persisted: true),
    IuiKindDescriptor(kind: 'meeting-notes', category: 'office', minVersion: 2, aliases: ['minutes', 'action-items'], persisted: true),
    IuiKindDescriptor(kind: 'source-matrix', category: 'office', minVersion: 2, aliases: ['cross-check', 'fact-check']),
    IuiKindDescriptor(kind: 'report', category: 'office', minVersion: 2, aliases: ['analysis-report', 'dynamic-report']),
    IuiKindDescriptor(kind: 'batch-preview', category: 'office', minVersion: 2, aliases: ['bulk-preview', 'batch-action'], mutatingAction: true),
    IuiKindDescriptor(kind: 'sources', category: 'office', aliases: ['citations', 'references', 'refs', 'evidence']),
    IuiKindDescriptor(kind: 'follow-up', category: 'office', aliases: ['followup', 'waiting-reply', 'inbox-triage'], persisted: true),
    IuiKindDescriptor(kind: 'cards', category: 'office', aliases: ['card-grid', 'list', 'items']),
    IuiKindDescriptor(kind: 'comparison', category: 'office', aliases: ['compare']),
    IuiKindDescriptor(kind: 'gallery', category: 'office', aliases: ['images', 'photos']),
    IuiKindDescriptor(kind: 'accordion', category: 'office', aliases: ['faq']),
    IuiKindDescriptor(kind: 'link', category: 'office', aliases: ['url']),

    // Learning & Knowledge
    IuiKindDescriptor(kind: 'study-steps', category: 'study', aliases: ['step-by-step', 'solution', 'walkthrough', 'derivation'], persisted: true),
    IuiKindDescriptor(kind: 'formula', category: 'study', aliases: ['equation', 'math']),
    IuiKindDescriptor(kind: 'math-explorer', category: 'study', aliases: ['math_explorer']),
    IuiKindDescriptor(kind: 'quiz', category: 'study', aliases: ['trivia', 'q&a', 'questions', 'practice'], persisted: true),
    IuiKindDescriptor(kind: 'flashcards', category: 'study', aliases: ['flashcard', 'study', 'vocab'], persisted: true),
    IuiKindDescriptor(kind: 'mind-map', category: 'study', minVersion: 2, aliases: ['concept-graph', 'knowledge-map', 'mindmap']),
    IuiKindDescriptor(kind: 'language-study', category: 'study', minVersion: 2, aliases: ['vocab-study', 'grammar', 'phrase-study']),
    IuiKindDescriptor(kind: 'history-timeline', category: 'study', minVersion: 2, aliases: ['era-timeline', 'chronology', 'timeline']),

    // Coding & Device Operations
    IuiKindDescriptor(kind: 'code', category: 'devops', aliases: ['snippet', 'source']),
    IuiKindDescriptor(kind: 'code-tabs', category: 'devops', minVersion: 2, aliases: ['multi-file-code', 'code-viewer']),
    IuiKindDescriptor(kind: 'file-tree', category: 'devops', minVersion: 2, aliases: ['repo-tree', 'code-structure']),
    IuiKindDescriptor(kind: 'file-diff', category: 'devops', aliases: ['diff', 'patch', 'changes', 'code-diff'], persisted: true),
    IuiKindDescriptor(kind: 'task-log', category: 'devops', minVersion: 2, aliases: ['run-log', 'job-progress', 'build-log']),
    IuiKindDescriptor(kind: 'error-card', category: 'devops', minVersion: 2, aliases: ['diagnostic', 'traceback', 'error-locate']),
    IuiKindDescriptor(kind: 'device-status', category: 'devops', minVersion: 2, aliases: ['system-status', 'resources', 'storage']),
    IuiKindDescriptor(kind: 'handoff', category: 'devops', minVersion: 2, aliases: ['file-handoff', 'phone-mac', 'transfer']),
    IuiKindDescriptor(kind: 'permission-confirm', category: 'devops', minVersion: 2, aliases: ['remote-confirm', 'approval'], mutatingAction: true),
    IuiKindDescriptor(kind: 'status', category: 'devops', aliases: ['health']),
    IuiKindDescriptor(kind: 'kv', category: 'devops', aliases: ['key-value', 'key_value', 'info', 'facts']),
    IuiKindDescriptor(kind: 'progress', category: 'devops', aliases: ['steps']),
    IuiKindDescriptor(kind: 'metric', category: 'devops', aliases: ['kpi']),
    IuiKindDescriptor(kind: 'dashboard', category: 'devops', aliases: ['metrics']),
    IuiKindDescriptor(kind: 'usage', category: 'devops', aliases: ['quota']),

    // Micro-tools & Inputs
    IuiKindDescriptor(kind: 'calculator', category: 'tools', aliases: ['calc', 'simulator']),
    IuiKindDescriptor(kind: 'unit-converter', category: 'tools', minVersion: 2, aliases: ['convert', 'units']),
    IuiKindDescriptor(kind: 'date-calc', category: 'tools', minVersion: 2, aliases: ['date-calculator', 'days-between']),
    IuiKindDescriptor(kind: 'timezone', category: 'tools', minVersion: 2, aliases: ['world-clock', 'timezones', 'tz-compare']),
    IuiKindDescriptor(kind: 'dynamic-form', category: 'tools', minVersion: 2, aliases: ['conditional-form']),
    IuiKindDescriptor(kind: 'wizard', category: 'tools', minVersion: 2, aliases: ['stepper-form', 'multi-step']),
    IuiKindDescriptor(kind: 'timer', category: 'tools', minVersion: 2, aliases: ['countdown', 'pomodoro', 'pacer', 'metronome'], capabilities: ['timer'], fallbackKind: 'kv'),
    IuiKindDescriptor(kind: 'actions', category: 'tools', aliases: ['action', 'buttons', 'button-group', 'choices']),
    IuiKindDescriptor(kind: 'form', category: 'tools', aliases: ['inputs', 'survey', 'fields']),
    IuiKindDescriptor(kind: 'html', category: 'tools', aliases: ['html-widget', 'iframe', 'web'], capabilities: ['html']),
  ];

  static final Map<String, IuiKindDescriptor> _byKind = {
    for (final d in descriptors) d.kind: d,
  };

  static final Map<String, String> _aliasMap = {
    for (final d in descriptors) ...{
      d.kind: d.kind,
      for (final a in d.aliases) a: d.kind,
    },
  };

  static String resolveKind(String raw) {
    final key = raw.trim().toLowerCase();
    return _aliasMap[key] ?? key;
  }

  static IuiKindDescriptor? lookup(String raw) => _byKind[resolveKind(raw)];

  static bool isPersisted(String raw) => lookup(raw)?.persisted ?? false;

  static Set<String> get allCanonicalKinds => _byKind.keys.toSet();
}

/// Flow block kinds supported inside `kind: "answer"`.
const Set<String> kIuiFlowBlockKinds = {
  // v1
  'text',
  'heading',
  'guide',
  'choice',
  'range',
  'result',
  'time',
  'bar',
  'check',
  'revision',
  'detail',
  'trend',
  'sketch',
  'visual',
  'chart',
  'function',
  'diagram',
  'table',
  // v2 layout & composition
  'row',
  'split',
  'grid',
  'tabs',
  'each',
  'group',
  'inline-var',
  'glossary',
  'callout',
  'toc',
  'bilingual',
  'editable-snippet',
  'ask-followup',
  'radar',
  'heatmap',
  'box-plot',
  'waterfall',
  'treemap',
  'sankey',
  'gantt',
  'calendar-heatmap',
  'parametric',
  'surface-3d',
  'schematic',
  'canvas',
  'animator',
  'unit-converter',
  'date-calc',
  'timezone',
  'timer',
  'code',
  'code-tabs',
  'file-tree',
  'file-diff',
  'task-log',
  'error-card',
  'device-status',
  'handoff',
  'permission-confirm',
  'sources',
  'kv',
  'metric',
  'usage',
  'progress',
  'status',
  'tasks',
  'cards',
  'comparison',
  'budget',
  'agenda',
  'week-plan',
  'habit-tracker',
  'weather',
  'weather-compare',
  'itinerary',
  'map',
  'booking',
  'goal-review',
  'email-draft',
  'file-preview',
  'doc-review',
  'spreadsheet',
  'meeting-notes',
  'source-matrix',
  'report',
  'batch-preview',
  'dynamic-form',
  'wizard',
  'recipe',
  'decision',
  'mind-map',
  'language-study',
  'history-timeline',
  'quiz',
  'flashcards',
  'accordion',
  'actions',
};
