import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../core/moze_diagnostics_log.dart';

/// Installed via `ErrorWidget.builder` in `main()`.
///
/// Replaces the default grey (release) / red (debug) box with a card offering
/// route back, subtree retry, and redacted diagnostic copy.
Widget mozeErrorWidgetBuilder(FlutterErrorDetails details) {
  mozeLog.error('widget-build', 'Widget build failed', details.exception, details.stack);
  return MozeErrorRecoveryCard(
    error: details.exception,
    stackTrace: details.stack,
  );
}

/// Wraps a route (or screen subtree) so retry can remount a fresh subtree
/// after [mozeErrorWidgetBuilder] replaces a failed descendant.
class MozeRouteErrorBoundary extends StatefulWidget {
  const MozeRouteErrorBoundary({
    required this.child,
    this.onRetry,
    super.key,
  });

  final Widget child;
  final VoidCallback? onRetry;

  @override
  State<MozeRouteErrorBoundary> createState() => _MozeRouteErrorBoundaryState();
}

class _MozeRouteErrorBoundaryState extends State<MozeRouteErrorBoundary> {
  int _generation = 0;

  void retry() {
    setState(() => _generation++);
    widget.onRetry?.call();
  }

  @override
  Widget build(BuildContext context) {
    return _MozeRouteRetryScope(
      retry: retry,
      child: KeyedSubtree(
        key: ValueKey<int>(_generation),
        child: widget.child,
      ),
    );
  }
}

class _MozeRouteRetryScope extends InheritedWidget {
  const _MozeRouteRetryScope({required this.retry, required super.child});

  final VoidCallback retry;

  @override
  bool updateShouldNotify(_MozeRouteRetryScope oldWidget) =>
      retry != oldWidget.retry;
}

/// The recoverable error card rendered by [mozeErrorWidgetBuilder].
class MozeErrorRecoveryCard extends StatelessWidget {
  const MozeErrorRecoveryCard({
    this.error,
    this.stackTrace,
    this.onRetry,
    super.key,
  });

  final Object? error;
  final StackTrace? stackTrace;
  final VoidCallback? onRetry;

  Future<void> _copy(BuildContext context) async {
    final isZh = Localizations.localeOf(context)
        .languageCode
        .toLowerCase()
        .startsWith('zh');
    final text = StringBuffer()
      ..writeln(isZh ? 'Moze 页面错误诊断' : 'Moze page error diagnostics')
      ..writeln('time: ${DateTime.now().toUtc().toIso8601String()}')
      ..writeln('errorType: ${error?.runtimeType ?? 'unknown'}');
    if (stackTrace != null) {
      text.writeln(stackTrace.toString().split('\n').take(6).join('\n'));
    }
    text.write('\n${mozeLog.exportText(maxEntries: 20)}');
    await Clipboard.setData(ClipboardData(text: text.toString()));
    if (!context.mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger?.showSnackBar(SnackBar(
      content: Text(isZh ? '已复制错误诊断' : 'Error diagnostics copied'),
    ));
  }

  void _retry(BuildContext context) {
    final scope = context.getInheritedWidgetOfExactType<_MozeRouteRetryScope>();
    if (scope != null) {
      scope.retry();
      return;
    }
    // ErrorWidget is mounted as the child of the element whose build() threw.
    // Marking that element dirty re-runs the original build() in place without
    // disturbing sibling routes or Navigator state.
    Element? candidate;
    context.visitAncestorElements((element) {
      if (element.widget is ErrorWidget) {
        candidate = element;
        return false;
      }
      return true;
    });
    final errorElement = candidate;
    if (errorElement != null) {
      errorElement.visitAncestorElements((parent) {
        parent.markNeedsBuild();
        return false;
      });
    }
    onRetry?.call();
  }

  @override
  Widget build(BuildContext context) {
    final isZh = Localizations.localeOf(context)
        .languageCode
        .toLowerCase()
        .startsWith('zh');
    final hasNavigator = Navigator.maybeOf(context) != null;
    return Material(
      color: Theme.of(context).colorScheme.surface,
      child: SafeArea(
        child: CallbackShortcuts(
          bindings: <ShortcutActivator, VoidCallback>{
            const SingleActivator(LogicalKeyboardKey.escape): () {
              Navigator.maybeOf(context)?.maybePop();
            },
          },
          child: Focus(
            autofocus: true,
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 520),
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Card(
                    key: const ValueKey('moze-error-card'),
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            isZh ? '页面加载遇到问题' : 'This page ran into a problem',
                            style: Theme.of(context).textTheme.titleLarge,
                          ),
                          const SizedBox(height: 8),
                          Text(
                            isZh
                                ? '应用仍在运行。你可以返回上一页、重试本页或复制脱敏诊断信息。'
                                : 'Moze is still running. Go back, retry this page, or copy redacted diagnostics.',
                            style: Theme.of(context).textTheme.bodyMedium,
                          ),
                          const SizedBox(height: 20),
                          Wrap(
                            spacing: 10,
                            runSpacing: 10,
                            children: [
                              if (hasNavigator)
                                FilledButton.tonalIcon(
                                  key: const ValueKey('moze-error-back'),
                                  onPressed: () =>
                                      Navigator.of(context).maybePop(),
                                  icon: const Icon(Icons.arrow_back),
                                  label: Text(isZh ? '返回上一页' : 'Go back'),
                                ),
                              FilledButton.icon(
                                key: const ValueKey('moze-error-retry'),
                                onPressed: () => _retry(context),
                                icon: const Icon(Icons.refresh),
                                label: Text(isZh ? '重试' : 'Retry'),
                              ),
                              OutlinedButton.icon(
                                key: const ValueKey('moze-error-copy'),
                                onPressed: () => _copy(context),
                                icon: const Icon(Icons.copy_all_outlined),
                                label: Text(isZh ? '复制诊断' : 'Copy diagnostics'),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}


/// Drop-in [MaterialPageRoute] that mounts a [MozeRouteErrorBoundary] around
/// each route's content so retry remounts only that route's subtree.
class MozePageRoute<T> extends MaterialPageRoute<T> {
  MozePageRoute({
    required super.builder,
    super.settings,
    super.maintainState = true,
    super.fullscreenDialog = false,
    super.allowSnapshotting = true,
  });

  @override
  Widget buildContent(BuildContext context) =>
      MozeRouteErrorBoundary(child: super.buildContent(context));
}
