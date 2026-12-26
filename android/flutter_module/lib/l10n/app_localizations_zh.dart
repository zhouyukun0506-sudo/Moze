// ignore_for_file: deprecated_member_use

// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Chinese (`zh`).
class AppLocalizationsZh extends AppLocalizations {
  AppLocalizationsZh([String locale = 'zh']) : super(locale);

  @override
  String get appTitle => 'Moze';

  @override
  String get diffUnified => '单栏';

  @override
  String get diffSplit => '对比';

  @override
  String get diffCopy => '复制 Diff';

  @override
  String get mermaidDiagram => '图表';

  @override
  String get mermaidSource => '源码';

  @override
  String get imageAskRegion => '框选提问';

  @override
  String get imageDragPrompt => '拖动框选局部区域';

  @override
  String get imageConfirmRegion => '就框选区域提问';

  @override
  String get incognitoLabel => '无痕私密会话';

  @override
  String get incognitoLocalLock => '仅限本地模型';

  @override
  String get offlineReadOnlyBanner => '离线只读快照 · 待发送消息将暂存发件箱';

  @override
  String get continuityApplyChips => '带入已确认决定与未决项';

  @override
  String get fsrsAgain => '重来';

  @override
  String get fsrsHard => '困难';

  @override
  String get fsrsGood => '记住';

  @override
  String get fsrsEasy => '轻松';

  @override
  String get worktreeMergeReady => '可一键合并';

  @override
  String get worktreeConflictDetected => '检测到合并冲突';

  @override
  String get costBreakerPaused => '单回合费用触及熔断上限，已暂停';
}
