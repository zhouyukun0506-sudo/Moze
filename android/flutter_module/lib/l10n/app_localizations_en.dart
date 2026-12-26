// ignore_for_file: deprecated_member_use

// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for English (`en`).
class AppLocalizationsEn extends AppLocalizations {
  AppLocalizationsEn([String locale = 'en']) : super(locale);

  @override
  String get appTitle => 'Moze';

  @override
  String get diffUnified => 'Unified';

  @override
  String get diffSplit => 'Split';

  @override
  String get diffCopy => 'Copy diff';

  @override
  String get mermaidDiagram => 'Diagram';

  @override
  String get mermaidSource => 'Source';

  @override
  String get imageAskRegion => 'Ask region';

  @override
  String get imageDragPrompt => 'Drag to select a region';

  @override
  String get imageConfirmRegion => 'Ask about selected region';

  @override
  String get incognitoLabel => 'Incognito session';

  @override
  String get incognitoLocalLock => 'Local model only';

  @override
  String get offlineReadOnlyBanner =>
      'Offline read-only snapshot · messages queue in Outbox';

  @override
  String get continuityApplyChips => 'Carry project decisions & open items';

  @override
  String get fsrsAgain => 'Again';

  @override
  String get fsrsHard => 'Hard';

  @override
  String get fsrsGood => 'Good';

  @override
  String get fsrsEasy => 'Easy';

  @override
  String get worktreeMergeReady => 'Ready to merge';

  @override
  String get worktreeConflictDetected => 'Merge conflict detected';

  @override
  String get costBreakerPaused => 'Turn paused by budget circuit breaker';
}
