import 'dart:async';

import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, TargetPlatform;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fl_clash/ui/shape.dart';
import 'package:fl_clash/ui/segmented_control.dart';
import 'package:fl_clash/ui/surface.dart';
import 'widgets/moze_settings_layout.dart';
import 'widgets/mobile_access_badge.dart';

import 'app_icon.dart';
import 'computer_workspace_page.dart';
import 'primary_core.dart';
import 'workspace_scope.dart';
import 'widgets/paired_phone_panel.dart';
import 'widgets/phone_relay_page.dart';
import 'moze_selectable_text.dart';
import 'remote_desktop_page.dart';
import 'widgets/moze_remote_theme_guard.dart';
import 'widgets/moze_product_components.dart';

const _frontend = MethodChannel('com.openmausbot.android/frontend');

String _t(BuildContext context, String english, String chinese) =>
    Localizations.localeOf(context).languageCode.toLowerCase().startsWith('zh')
        ? chinese
        : english;

String _expiry(int at, BuildContext context) {
  if (at <= 0) return '';
  final date = DateTime.fromMillisecondsSinceEpoch(at);
  final localizations = MaterialLocalizations.of(context);
  return '${localizations.formatShortDate(date)} '
      '${localizations.formatTimeOfDay(TimeOfDay.fromDateTime(date), alwaysUse24HourFormat: true)}';
}

/// Manages cross-device pairing and Companion connections across Android (client)
/// and macOS (host). Uses self-signed TLS + SHA-256 certificate fingerprint
/// pinning on LAN/Bonjour so DHCP IP changes work without cleartext HTTP.
class DeviceAddPage extends StatefulWidget {
  const DeviceAddPage({
    this.onOpenRoute,
    this.onPhoneRegistryChanged,
    super.key,
  });

  final ValueChanged<String>? onOpenRoute;
  final Future<void> Function()? onPhoneRegistryChanged;

  @override
  State<DeviceAddPage> createState() => _DeviceAddPageState();
}

class _DeviceAddPageState extends State<DeviceAddPage> {
  final TextEditingController _computerAddress = TextEditingController();
  final TextEditingController _computerCode = TextEditingController();
  final _codeFocus = FocusNode();
  bool _invalidCode = false;
  final bool _remoteControlSupported =
      defaultTargetPlatform == TargetPlatform.android;
  bool _computerConnecting = false;
  bool _scanningQr = false;
  bool _phoneAccessSupported = defaultTargetPlatform == TargetPlatform.macOS;
  bool _phoneAccessEnabled = false;
  bool _phoneAccessBusy = false;
  bool _phoneAccessTls = false;
  String? _phoneAccessAddress;
  String? _phoneAccessFingerprint;
  Map<String, Object?> _hostDesktop = const {};
  String? _computerMessage;
  String? _phoneAccessError;
  List<Map<String, Object?>> _computers = const [];
  List<Map<String, Object?>> _discovered = const [];
  bool _loading = true;
  bool _creating = false;
  String? _busyOffer;
  String? _error;
  String _host = '';
  List<Map<String, Object?>> _offers = const [];
  String _scope = 'admin';
  Timer? _discoveryTimer;
  Timer? _pairingTimer;
  String? _watchRef;
  String? _pairingMessage;
  int _watchLimit = 0;
  int _readEpoch = 0;
  int _offersEpoch = 0;
  bool _changingPhone = false;
  bool _openingRelay = false;
  bool _registryUnavailable = false;
  List<PairedPhone>? _phones;
  bool get _mac => defaultTargetPlatform == TargetPlatform.macOS;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
    unawaited(_loadPhoneAccessState());
    unawaited(_loadComputerConnections());
    if (defaultTargetPlatform == TargetPlatform.android) {
      unawaited(_loadDiscoveredComputers());
      _discoveryTimer = Timer.periodic(
        const Duration(seconds: 4),
        (_) => unawaited(_loadDiscoveredComputers()),
      );
    }
  }

  @override
  void dispose() {
    _discoveryTimer?.cancel();
    _stopWatching();
    _computerAddress.dispose();
    _computerCode.dispose();
    _codeFocus.dispose();
    super.dispose();
  }

  void _stopWatching() {
    _pairingTimer?.cancel();
    _pairingTimer = null;
    _watchRef = null;
    _readEpoch++;
  }

  void _watch(Map<String, Object?> offer) {
    final ref = offer['pairingRef'];
    if (!_mac || ref is! String || ref.isEmpty || ref == _watchRef) return;
    _stopWatching();
    _watchRef = ref;
    _pairingMessage = null;
    // Redeemed phones have five minutes to prove receipt. A lost status
    // connection must not cause an indefinite background loop.
    _watchLimit = DateTime.now().millisecondsSinceEpoch + 7 * 60 * 1000;
    _scheduleStatus();
  }

  void _scheduleStatus() {
    _pairingTimer?.cancel();
    if (!mounted || _watchRef == null || _phoneAccessBusy ||
        _changingPhone || _creating || _busyOffer != null) {
      return;
    }
    _pairingTimer = Timer(const Duration(milliseconds: 900), () {
      if (!mounted || _watchRef == null) return;
      if (DateTime.now().millisecondsSinceEpoch > _watchLimit) {
        _stopWatching();
        setState(() {
          _offers = const [];
          _pairingMessage = _t(context, 'Pairing timed out. Create a new code.', '配对超时，请重新生成二维码。');
        });
        return;
      }
      unawaited(_loadPhoneAccessState(poll: true));
    });
  }

  void _applyPhoneAccess(Map<String, Object?> state, {bool poll = false}) {
    _phoneAccessSupported = state['supported'] == true || _mac;
    _phoneAccessEnabled = state['enabled'] == true;
    _phoneAccessTls = state['tls'] == true || state['endToEndEncrypted'] == true;
    _phoneAccessAddress = state['address'] as String?;
    _phoneAccessFingerprint = state['tlsFingerprint'] as String?;
    final desktop = state['desktop'];
    if (!poll && desktop is Map) {
      _hostDesktop = Map<String, Object?>.from(desktop);
    }
    _phoneAccessError = state['ready'] == false && _phoneAccessEnabled
        ? _t(context, 'No local network address is available.', '未找到可用的局域网地址。')
        : null;
    if (!_mac) return;
    _phones = PairedPhone.read(state);
    _registryUnavailable = _phoneAccessEnabled &&
        (state['devicesUnreadable'] == true || (state.containsKey('pairedPhones') && _phones == null));
    if (!_phoneAccessEnabled) {
      _stopWatching();
      _offers = const [];
      _pairingMessage = null;
    }
  }

  // Called inside setState. A completed pairing needs a receipt for this
  // specific QR and a current, confirmed registry entry for that identity.
  bool _consumeReceipt(Map<String, Object?> state) {
    final ref = _watchRef;
    final progress = state['pairingProgress'];
    final rows = _phones;
    if (ref == null || progress is! Map || rows == null ||
        _registryUnavailable || !progress.containsKey('openRef')) {
      return false;
    }
    final receipt = progress['receipt'];
    if (receipt is Map && receipt['ref'] == ref) {
      _offers = const [];
      if (receipt['confirmed'] == true &&
          rows.any((p) => p.id == receipt['id'] && !p.pending)) {
        _stopWatching();
        _pairingMessage = null;
        return true;
      }
      _pairingMessage = _t(context, 'Verifying the phone…', '正在验证手机连接…');
    } else if (progress['openRef'] != ref) {
      _stopWatching();
      _offers = const [];
      _pairingMessage = _t(context, 'Code closed or expired. Create another to pair.', '二维码已关闭或过期，请重新生成。');
    }
    return false;
  }

  Future<void> _notifyRegistryChanged() async {
    try {
      await widget.onPhoneRegistryChanged?.call();
    } on PlatformException {
      if (mounted) _notice(_t(context, 'Refresh the device sidebar.', '请刷新设备侧栏。'));
    }
  }

  Future<void> _loadPhoneAccessState({bool poll = false}) async {
    final request = ++_readEpoch;
    _pairingTimer?.cancel();
    try {
      final state = await _frontend.invokeMapMethod<String, Object?>(
          'getPhoneAccessState', poll ? {'pairingOnly': true} : null);
      if (!mounted || request != _readEpoch) return;
      if (state == null) {
        if (_mac) {
          setState(() {
            _phoneAccessError = _t(context, 'Mac phone connection status is unavailable.', 'Mac 手机连接状态暂不可用。');
            _phones = null;
            _registryUnavailable = true;
          });
        }
        return;
      }
      var success = false;
      setState(() {
        _applyPhoneAccess(state, poll: poll);
        success = _consumeReceipt(state);
      });
      if (success) {
        ScaffoldMessenger.maybeOf(context)?.removeCurrentSnackBar();
        _notice(_t(context, 'Phone paired successfully', '手机已配对成功'));
        unawaited(_notifyRegistryChanged());
      }
    } on PlatformException catch (error) {
      if (mounted && request == _readEpoch) {
        setState(() {
          _phoneAccessSupported = _mac;
          _phones = null;
          _registryUnavailable = _mac;
          _phoneAccessError = error.message ??
              _t(context, 'Mac phone connection status is unavailable.', 'Mac 手机连接状态暂不可用。');
        });
      }
    } finally {
      if (mounted && request == _readEpoch) _scheduleStatus();
    }
  }

  Future<void> _changePhone(PairedPhone phone, String? newName) async {
    if (!_mac || _changingPhone || _phoneAccessBusy || !_phoneAccessEnabled ||
        _registryUnavailable || _phones?.any((p) => p.id == phone.id && p.name == phone.name) != true) {
      return;
    }
    _readEpoch++;
    _pairingTimer?.cancel();
    setState(() => _changingPhone = true);
    final revoke = newName == null;
    try {
      final response = await _frontend.invokeMapMethod<String, Object?>(
          revoke ? 'revokePairedPhone' : 'renamePairedPhone', {
        'id': phone.id, if (!revoke) 'name': newName,
      });
      if (!mounted) return;
      if (response?['ok'] != true || response?['id'] != phone.id) {
        _notice(_t(context, 'Phone change was not confirmed.', '手机变更未得到确认。'));
        return;
      }
      await _loadPhoneAccessState();
      if (!mounted) return;
      unawaited(_notifyRegistryChanged());
      _notice(revoke ? _t(context, 'Pairing revoked', '已撤销配对')
          : _t(context, 'Phone renamed', '已重命名手机'));
    } on PlatformException catch (error) {
      if (mounted) {
        _notice(error.message ?? _t(context, 'Could not update this phone.', '无法更新这台手机。'));
        await _loadPhoneAccessState();
      }
    } finally {
      if (mounted) {
        setState(() => _changingPhone = false);
        _scheduleStatus();
      }
    }
  }

  Future<void> _setPhoneAccess(bool enabled) async {
    if (_phoneAccessBusy || _changingPhone || _creating || _busyOffer != null) {
      return;
    }
    _readEpoch++;
    _pairingTimer?.cancel();
    setState(() {
      _phoneAccessBusy = true;
      _phoneAccessError = null;
    });
    try {
      final state = await _frontend.invokeMapMethod<String, Object?>(
          'setPhoneAccessEnabled', {'enabled': enabled});
      if (!mounted) return;
      if (state == null) {
        throw PlatformException(code: 'phone_access_unconfirmed');
      }
      setState(() => _applyPhoneAccess(state));
      await _load();
    } on PlatformException catch (error) {
      if (mounted) {
        setState(() => _phoneAccessError = error.message ??
            _t(context, 'Phone access could not be changed.', '无法更改手机连接设置。'));
      }
    } finally {
      if (mounted) {
        setState(() => _phoneAccessBusy = false);
        _scheduleStatus();
      }
    }
  }

  Future<void> _loadComputerConnections() async {
    if (defaultTargetPlatform != TargetPlatform.android) return;
    try {
      final rows =
          await _frontend.invokeListMethod<Object?>('getComputerConnections');
      if (!mounted) return;
      setState(() => _computers = _maps(rows));
    } on PlatformException catch (error) {
      if (mounted) setState(() => _computerMessage = error.message);
    }
  }

  Future<void> _loadDiscoveredComputers() async {
    if (defaultTargetPlatform != TargetPlatform.android) return;
    try {
      final rows =
          await _frontend.invokeListMethod<Object?>('getDiscoveredComputers');
      if (!mounted) return;
      setState(() => _discovered = _maps(rows));
    } catch (_) {
      // Discovery is best-effort on LAN; silent if unsupported in mock tests.
    }
  }

  Future<void> _refresh() async {
    await Future.wait([
      _load(),
      _loadPhoneAccessState(),
      _loadComputerConnections(),
      _loadDiscoveredComputers(),
    ]);
  }

  Future<void> _connectComputer({
    String? addressOverride,
    String? codeOverride,
    String? fingerprint,
  }) async {
    if (_computerConnecting) return;
    final address = (addressOverride ?? _computerAddress.text).trim();
    final code = _digits(codeOverride ?? _computerCode.text);
    if (code == null) {
      setState(()=> _invalidCode = true);
      _codeFocus.requestFocus();
      return;
    }
    setState(() {
      _computerConnecting = true;
      _computerMessage =
          _t(context, 'Connecting and verifying the pairing…', '正在连接并验证配对…');
    });
    try {
      final args = <String, Object?>{
        'address': address,
        'code': code,
      };
      if (fingerprint != null && fingerprint.isNotEmpty) {
        args['fingerprint'] = fingerprint;
      }
      final row = await _frontend.invokeMapMethod<String, Object?>(
          'connectComputer', args);
      if (!mounted) return;
      if (codeOverride == null) _computerCode.clear();
      setState(() {
        _computerMessage = _t(context,
            'Computer connected. Pairing was verified.', '电脑已连接，配对凭证已验证。');
        if (row != null) {
          _computers = [
            row,
            ..._computers.where((item) => '${item['id']}' != '${row['id']}'),
          ];
        }
      });
      await _loadComputerConnections();
    } on PlatformException catch (error) {
      if (mounted) {
        setState(() => _computerMessage = error.message ??
            _t(
                context,
                'Connection failed. Check the address and pairing code.',
                '连接失败，请检查地址和配对码。'));
      }
    } finally {
      if (mounted) setState(() => _computerConnecting = false);
    }
  }

  Future<void> _pairDiscoveredMac(Map<String, Object?> discovered) async {
    final name = '${discovered['name'] ?? discovered['host'] ?? 'Mac'}';
    final address = '${discovered['address'] ?? ''}';
    final fp = '${discovered['fp'] ?? ''}';
    final code = await showDialog<String>(
      context: context,
      builder: (_) => _PairCodeDialog(name: name, address: address),
    );
    if (code == null || code.isEmpty || !mounted) return;
    await _connectComputer(
      addressOverride: address,
      codeOverride: code,
      fingerprint: fp.isEmpty ? null : fp,
    );
  }

  Future<void> _scanAndConnectComputer() async {
    if (_computerConnecting || _scanningQr) return;
    setState(() {
      _scanningQr = true;
      _computerMessage = null;
    });
    try {
      final link = await _frontend.invokeMethod<String>('scanPairingQr');
      if (!mounted || link == null || link.trim().isEmpty) return;
      setState(() {
        _scanningQr = false;
        _computerConnecting = true;
        _computerMessage =
            _t(context, 'Verifying Mac pairing…', '正在验证 Mac 配对…');
      });
      final row = await _frontend.invokeMapMethod<String, Object?>(
          'connectComputerQr', {'link': link});
      if (!mounted) return;
      setState(() {
        _computerMessage = _t(
            context,
            'Mac paired. The connection is limited to your trusted local network.',
            'Mac 已配对。连接仅限可信的本地网络。');
        if (row != null) {
          _computers = [
            row,
            ..._computers.where((item) => '${item['id']}' != '${row['id']}'),
          ];
        }
      });
      await _loadComputerConnections();
    } on PlatformException catch (error) {
      if (mounted) {
        setState(() => _computerMessage = error.message ??
            _t(context, 'QR pairing failed. Scan a current Moze Mac QR.',
                '二维码配对失败，请扫描当前有效的 Mac Moze 二维码。'));
      }
    } finally {
      if (mounted) {
        setState(() {
          _scanningQr = false;
          _computerConnecting = false;
        });
      }
    }
  }

  bool _eligibleForRelay(Map<String, Object?> computer) {
    final id = computer['id'], peer = computer['deviceId'], at = computer['pairedAt'];
    return id is String && PrimaryCore.validPeerId(id) &&
        peer is String && RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(peer) &&
        at is int && at > 0 && computer['tls'] == true &&
        computer['revoked'] != true && computer['paired'] != false;
  }

  Future<void> _openRelay(Map<String, Object?> computer) async {
    if (_openingRelay || defaultTargetPlatform != TargetPlatform.android ||
        !_eligibleForRelay(computer)) {
      return;
    }
    _openingRelay = true;
    final id = computer['id'];
    try {
      final ticket = await WorkspaceScope.capture();
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      if (ticket == null || !ticket.isLocal || !ticket.isCurrent || ticket.nativeEpoch == null ||
          !_computers.any((row) => identical(row,computer))) {
        _notice(_t(context, 'Open this phone’s workspace to manage access.', '请切到本机工作区管理授权。'));
        return;
      }
      await Navigator.of(context).push<void>(MaterialPageRoute(builder: (_) => PhoneRelayPage(
        computer: computer,
        onApprove: (macId, requestId, kind, _) async {
          if (macId != id || !ticket.isCurrent || !await ticket.verify()) {
            throw StateError('Phone workspace changed');
          }
          final result = await _frontend.invokeMapMethod<String,Object?>('executePhoneRelay', {
            'id': macId, 'requestId': requestId, 'kind': kind,
          });
          if (result == null) throw StateError('Unconfirmed relay result');
          return result;
        },
      )));
    } on PlatformException {
      if (mounted) _notice(_t(context, 'Could not verify collaboration access.', '暂时无法核验协同授权。'));
    } finally {
      _openingRelay = false;
    }
  }

  bool _changingGrant = false;

  Future<void> _shareWithAssistant(Map<String, Object?> computer, bool enabled) async {
    if (_changingGrant) return;
    final id = computer['id'];
    if (enabled && (id is! String || id.isEmpty)) return;
    setState(() => _changingGrant = true);
    try {
      await _frontend.invokeMethod<void>('setAssistantMac', {'id': enabled ? id : null});
      if (!mounted) return;
      setState(() {
        _computers = [
          for (final item in _computers)
            {...item, 'assistantEnabled': enabled && item['id'] == id},
        ];
        _computerMessage = enabled
            ? _t(context, 'Only this Mac is shared with the assistant.', '仅允许助手操作这台 Mac。')
            : _t(context, 'Assistant access is off.', '已关闭助手访问。');
      });
    } on PlatformException catch (error) {
      if (mounted) setState(() => _computerMessage = error.message ?? error.code);
    } finally {
      if (mounted) setState(() => _changingGrant = false);
    }
  }

  Future<void> _disconnectComputer(Map<String, Object?> computer) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(_t(context, 'Disconnect computer?', '断开电脑连接？')),
        content: Text(_t(
            context,
            'This removes the saved credential from this phone. To revoke the device completely, remove it in the Mac companion device settings.',
            '这会从本机删除已保存凭据。要彻底撤销设备，请在 Mac 伴侣应用的设备设置中移除此手机。')),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(_t(context, 'Cancel', '取消'))),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(_t(context, 'Disconnect', '断开'))),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await _frontend
          .invokeMethod<void>('disconnectComputer', {'id': computer['id']});
      if (!mounted) return;
      setState(() {
        _computers =
            _computers.where((row) => row['id'] != computer['id']).toList();
        _computerMessage = _t(
            context,
            'Disconnected on this phone. Remove this device on the Mac to revoke it there.',
            '本机已断开。若要从 Mac 撤销，请在电脑端移除此设备。');
      });
    } on PlatformException catch (error) {
      if (mounted) {
        setState(() => _computerMessage = error.message ??
            _t(
                context,
                'The Mac could not confirm revocation. Try again while it is online.',
                'Mac 未确认撤销，请在电脑在线时重试。'));
      }
    }
  }

  Future<void> _load() async {
    final epoch = ++_offersEpoch;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final payload =
          await _frontend.invokeMapMethod<String, Object?>('getPairingOffers');
      if (!mounted || epoch != _offersEpoch) return;
      final oldRef = _watchRef;
      setState(() {
        _host = '${payload?['host'] ?? ''}';
        _offers = _maps(payload?['offers']);
        if (_offers.isNotEmpty) _watch(_offers.first);
        _error = payload?['error'] as String?;
        _loading = false;
      });
      // A QR may still be open when the page is revisited. Starting the
      // watch invalidates an earlier read; refresh the full host card once.
      if (_watchRef != null && oldRef != _watchRef) {
        await _loadPhoneAccessState();
      }
    } on PlatformException catch (error) {
      if (!mounted || epoch != _offersEpoch) return;
      setState(() {
        _error = error.message ??
            _t(context, 'Pairing codes could not be loaded.', '无法加载配对码。');
        _loading = false;
      });
    }
  }

  Future<void> _create() async {
    if (_creating || _busyOffer != null || _phoneAccessBusy || _changingPhone || _registryUnavailable) return;
    _offersEpoch++;
    _readEpoch++;
    _pairingTimer?.cancel();
    setState(() {
      _creating = true;
      _loading = false;
    });
    try {
      final offer = await _frontend.invokeMapMethod<String, Object?>(
          'createPairingOffer', {'scope': _scope});
      if (!mounted) return;
      if (offer != null) {
        setState(() {
          _offers = [
            offer,
            if (!_mac) ..._offers.where((item) => '${item['id']}' != '${offer['id']}'),
          ];
          _watch(offer);
        });
        _notice(_t(context, 'Pairing code created', '已创建配对码'));
      }
    } on PlatformException catch (error) {
      if (!mounted) return;
      _notice(error.message ??
          _t(context, 'The pairing code could not be created.', '无法创建配对码。'));
    } finally {
      if (mounted) {
        setState(() => _creating = false);
        _scheduleStatus();
      }
    }
  }

  Future<void> _cancel(Map<String, Object?> offer) async {
    final id = '${offer['id'] ?? ''}';
    if (id.isEmpty || _busyOffer != null || _creating || _phoneAccessBusy) return;
    _offersEpoch++;
    _readEpoch++;
    _pairingTimer?.cancel();
    setState(() {
      _busyOffer = id;
      _loading = false;
    });
    try {
      await _frontend.invokeMethod<void>('cancelPairingOffer', {'id': id});
      if (!mounted) return;
      setState(() {
        if (_watchRef == offer['pairingRef']) _stopWatching();
        _offers = _offers.where((item) => '${item['id']}' != id).toList();
        _pairingMessage = null;
      });
      _notice(_t(context, 'Pairing code cancelled', '已取消配对码'));
    } on PlatformException catch (error) {
      if (!mounted) return;
      _notice(error.message ??
          _t(context, 'The code was not cancelled.', '配对码未取消。'));
    } finally {
      if (mounted) {
        setState(() => _busyOffer = null);
        _scheduleStatus();
      }
    }
  }

  void _notice(String text) {
    if (!mounted) return;
    showMozeNotice(context, text);
  }

  void _copy(String text) {
    unawaited(Clipboard.setData(ClipboardData(text: text)));
    _notice(_t(context, 'Copied', '已复制'));
  }

  static List<Map<String, Object?>> _maps(Object? value) => value is List
      ? value
          .whereType<Map>()
          .map((item) => Map<String, Object?>.from(item))
          .toList(growable: false)
      : const [];

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        leading: const BackButton(),
        title: Text(_t(context, 'Connect a computer', '连接电脑')),
        actions: [
          IconButton(
            tooltip: _t(context, 'Refresh', '刷新'),
            onPressed: _loading || _changingPhone || _phoneAccessBusy || _creating || _busyOffer != null
                ? null : () => unawaited(_refresh()),
            icon: const AppIcon(Icons.refresh),
          ),
        ],
      ),
      body: SettingsPaneList(
        children: [
          if (_phoneAccessSupported) _macHostCard(context, scheme),
          if (_remoteControlSupported) ...[
            if (_phoneAccessSupported) const SizedBox(height: 12),
            _androidClientCard(context, scheme),
          ],
          const SizedBox(height: 12),
          _localPairingCard(context, scheme),
          if (_loading)
            const Padding(
              padding: EdgeInsets.only(top: 10),
              child: LinearProgressIndicator(minHeight: 2),
            ),
          if (_error != null)
            MozeFeedback(
              title: _t(context, 'Devices unavailable', '暂时无法读取设备'),
              message: _error!,
              error: true,
              actionLabel: _t(context, 'Retry', '重试'),
              onAction: () => unawaited(_refresh()),
            ),
          if (_offers.isNotEmpty) ...[
            MozeSectionHeader(_t(context, 'Open codes', '未使用的配对码')),
            for (final offer in _offers) _offerCard(context, offer),
          ] else if (_pairingMessage != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 14, 4, 0),
              child: Semantics(
                liveRegion: true,
                child: Text(_pairingMessage!, style: MozeStyle.metadata(context)),
              ),
            )
          else if (!_loading)
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 14, 4, 0),
              child: Text(
                  _t(context, 'No open codes right now.', '当前没有未使用的配对码。'),
                  style: Theme.of(context).textTheme.bodySmall),
            ),
          if (_mac) ...[
            if (_phoneAccessEnabled || _registryUnavailable)
              PairedPhonePanel(
                phones: _phones,
                busy: _changingPhone || _phoneAccessBusy,
                onRefresh: () => unawaited(_loadPhoneAccessState()),
                onChange: (phone, name) => unawaited(_changePhone(phone, name)),
              ),
            const SizedBox(height: 12),
            _macDesktopCard(context),
          ],
          if (widget.onOpenRoute != null) ...[
            const SizedBox(height: 12),
            Card(
              child: ListTile(
                leading: const AppIcon(Icons.cloud_outlined),
                title: Text(_t(context, 'My Cloud', '我的云')),
                subtitle: Text(_t(
                    context, 'Run bots always-on in the cloud', '让机器人常驻云端运行')),
                trailing: const AppIcon(Icons.chevron_right),
                onTap: () => widget.onOpenRoute!('plan'),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _macHostCard(BuildContext context, ColorScheme scheme) {
    final fpPrefix = (_phoneAccessFingerprint != null &&
            _phoneAccessFingerprint!.length >= 12)
        ? _phoneAccessFingerprint!.substring(0, 12)
        : null;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          OverflowBar(
            alignment: MainAxisAlignment.spaceBetween,
            spacing: 8,
            children: [
              Row(mainAxisSize: MainAxisSize.min, children: [
                AppIcon(
                  _phoneAccessTls
                      ? Icons.verified_user_outlined
                      : Icons.wifi_tethering,
                  color: _phoneAccessEnabled
                      ? scheme.primary
                      : scheme.onSurfaceVariant,
                  size: 20,
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(_t(context, 'Allow phone control', '允许手机控制'),
                      style: Theme.of(context).textTheme.titleMedium),
                ),
              ]),
              if (_phoneAccessEnabled && _phoneAccessTls)
                MozeStatusLabel(
                  _t(context, 'TLS Pinned', 'TLS 指纹加密'),
                  icon: Icons.lock_outline,
                  tone: MozeTone.active,
                ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            _phoneAccessTls
                ? _t(
                    context,
                    'Open on the same trusted Wi‑Fi over TLS with certificate fingerprint pinning. Pair once via QR or 6-digit code.',
                    '仅在同一可信 Wi‑Fi 下开放直连，已启用自签名 TLS 与证书指纹校验，扫码或输入 6 位配对码即可加密连接。')
                : _t(
                    context,
                    'Makes this Mac available on the same trusted Wi‑Fi. Pairing is required.',
                    '仅在同一可信 Wi‑Fi 开放此电脑，仍需扫码配对，不会启用公网中继。'),
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 6),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(_phoneAccessEnabled
                ? _t(context, 'Phone access is on', '手机连接已开启')
                : _t(context, 'Phone access is off', '手机连接已关闭')),
            value: _phoneAccessEnabled,
            onChanged: _phoneAccessBusy || _changingPhone || _creating || _busyOffer != null
                ? null : _setPhoneAccess,
          ),
          if (_phoneAccessBusy) const LinearProgressIndicator(minHeight: 2),
          if (_phoneAccessEnabled && _phoneAccessAddress != null) ...[
            MozeSelectableText(
              _phoneAccessAddress!,
              key: const ValueKey('phone-access-address'),
              style: Theme.of(context)
                  .textTheme
                  .titleSmall
                  ?.copyWith(color: scheme.primary),
            ),
            if (fpPrefix != null)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  '${_t(context, 'TLS fingerprint', '证书指纹')}: $fpPrefix…',
                  style: Theme.of(context)
                      .textTheme
                      .labelSmall
                      ?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ),
          ],
          if (_phoneAccessError != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(_phoneAccessError!,
                  style: TextStyle(color: scheme.error)),
            ),
        ]),
      ),
    );
  }

  Widget _connectionBadge(BuildContext context, Map<String, Object?> computer) {
    final (label, icon, tone) = switch (computer['state']) {
      'connected' when computer['online'] == true =>
        (_t(context, 'Connected · session verified', '已连接 · 会话已验证'),
         Icons.check_circle_outline, MozeTone.active),
      'revoked' => (_t(context, 'Revoked on Mac · pair again', '已在 Mac 撤销 · 需重新配对'),
                    Icons.link_off, MozeTone.attention),
      'expired' => (_t(context, 'Session expired or revoked', '会话已过期或被撤销'),
                    Icons.timer_off_outlined, MozeTone.attention),
      _ => (_t(context, 'Offline · tap for details', '离线 · 点按查看原因'),
            Icons.wifi_off, MozeTone.neutral),
    };
    return MozeAccessBadge(label, icon: icon, tone: tone);
  }

  Widget _androidClientCard(BuildContext context, ColorScheme scheme) {
    return Card(
      color: context.raisedSurfaceLevel.colorOf(scheme),
      shape: AppShape.lg,
      child: Padding(
        padding: const EdgeInsets.all(MozeStyle.inset),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            AppIcon(Icons.devices_other_rounded, color: scheme.primary, size: 20),
            const SizedBox(width: 8),
            Expanded(
              child: Text(_t(context, 'Add a Mac', '添加 Mac'),
                  style: Theme.of(context).textTheme.titleMedium),
            ),
          ]),
          const SizedBox(height: 6),
          Text(
            _t(
                context,
                'Turn on Allow phone control on your Mac, then scan its QR code or pick a discovered Mac on the same Wi‑Fi.',
                '在 Mac Moze 开启“允许手机控制”，然后直接扫码，或在下方点选同一 Wi‑Fi 下发现的 Mac。'),
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              key: const ValueKey('scan-computer-pairing-qr'),
              onPressed: _computerConnecting || _scanningQr
                  ? null
                  : _scanAndConnectComputer,
              icon: _scanningQr || _computerConnecting
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : const AppIcon(Icons.qr_code_scanner, size: 18),
              label: Text(_scanningQr
                  ? _t(context, 'Opening camera…', '正在打开相机…')
                  : _computerConnecting
                      ? _t(context, 'Connecting…', '连接中…')
                      : _t(context, 'Scan to connect', '扫码连接')),
            ),
          ),
          if (_computerMessage != null)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Semantics(
                liveRegion: true,
                child: Container(
                  width: double.infinity,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: ShapeDecoration(
                    color: SurfaceLevel.block.colorOf(scheme),
                    shape: AppShape.md,
                  ),
                  child: Text(
                    _computerMessage!,
                    key: const ValueKey('computer-connection-status'),
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
              ),
            ),
          if (_computers.isNotEmpty) ...[
            const Divider(height: 24),
            Text(_t(context, 'Paired computers', '已配对的电脑'),
                style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 6),
            for (final computer in _computers)
              Card(
                margin: const EdgeInsets.only(bottom: 8),
                elevation: 0,
                color: SurfaceLevel.block.colorOf(scheme),
                shape: AppShape.md,
                child: Column(
                  children: [
                    ListTile(
                      onTap: () => Navigator.of(context).push<void>(
                        MaterialPageRoute(
                          builder: (_) =>
                              ComputerWorkspacePage(computer: computer),
                        ),
                      ),
                      leading: AppIcon(
                        computer['online'] == true
                            ? Icons.computer
                            : Icons.computer_outlined,
                        color: computer['online'] == true
                            ? scheme.primary
                            : scheme.onSurfaceVariant,
                      ),
                      title: Row(children: [
                        Flexible(
                          child: Text(
                            '${computer['label'] ?? _t(context, 'Mac', 'Mac')}',
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (computer['tls'] == true) ...[
                          const SizedBox(width: 6),
                          AppIcon(Icons.lock, size: 14, color: scheme.primary),
                        ],
                      ]),
                      subtitle: _connectionBadge(context, computer),
                      trailing: IconButton(
                        tooltip: _t(context, 'Disconnect this phone', '在本机断开'),
                        onPressed: () => _disconnectComputer(computer),
                        icon: const AppIcon(Icons.link_off),
                      ),
                    ),
                    SwitchListTile(
                      key: ValueKey('assistant-mac-${computer['id']}'),
                      title: Text(_t(context, 'Share with assistant', '允许助手操作')),
                      subtitle: Text(_t(context,
                          'Allow terminal commands and screen control on this Mac only. Manual remote control stays separate.',
                          '允许助手执行终端命令和控制屏幕。仅授权这一台，手动远控不受影响。')),
                      value: computer['assistantEnabled'] == true,
                      onChanged: _changingGrant ||
                              (computer['assistantEnabled'] != true && computer['online'] != true)
                          ? null
                          : (v) => _shareWithAssistant(computer, v),
                    ),
                    if (_eligibleForRelay(computer))
                      ListTile(
                        key: ValueKey('phone-collaboration-${computer['id']}'),
                        leading: const AppIcon(Icons.phonelink_lock_outlined),
                        title: Text(_t(context, 'Phone collaboration access', '手机协同授权')),
                        trailing: const AppIcon(Icons.chevron_right),
                        onTap: () => unawaited(_openRelay(computer)),
                      ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
                      child: SettingsActionLine(
                        threshold: 296,
                        equalWidths: true,
                        content: OutlinedButton.icon(
                            onPressed: () => Navigator.of(context).push<void>(
                              MaterialPageRoute(
                                builder: (_) =>
                                    ComputerWorkspacePage(computer: computer),
                              ),
                            ),
                            icon: const AppIcon(Icons.workspaces_outlined,
                                size: 16),
                            label: Text(_t(context, 'Workspace', '工作区')),
                          ),
                        action: FilledButton.tonalIcon(
                            onPressed: () => Navigator.of(context).push<void>(
                              MaterialPageRoute(
                                builder: (_) =>
                                    MozeProtectedRemote(child: RemoteDesktopPage(computer: computer)),
                              ),
                            ),
                            icon: const AppIcon(Icons.desktop_windows_outlined,
                                size: 16),
                            label: Text(_t(context, 'Desktop', '远程桌面')),
                          ),
                      ),
                    ),
                  ],
                ),
                ),

          ],
          if (_discovered.isNotEmpty) ...[
            const Divider(height: 24),
            Row(children: [
              Expanded(
                child: Text(_t(context, 'Nearby Macs on Wi‑Fi', '同一 Wi‑Fi 下的 Mac'),
                    style: Theme.of(context).textTheme.titleSmall),
              ),
              IconButton(
                tooltip: _t(context, 'Scan Wi‑Fi again', '重新搜索局域网'),
                onPressed: () => unawaited(_loadDiscoveredComputers()),
                icon: const AppIcon(Icons.radar, size: 18),
              ),
            ]),
            for (final item in _discovered)
              MozeSettingRow(
                icon: item['tls'] == true
                    ? Icons.verified_user_outlined
                    : Icons.laptop_mac,
                title: '${item['name'] ?? item['host'] ?? 'Mac'}',
                subtitle:
                    '${item['address'] ?? ''}${item['tls'] == true ? ' · TLS' : ''}',
                trailing: FilledButton.tonal(
                  onPressed: _computerConnecting
                      ? null
                      : () => unawaited(_pairDiscoveredMac(item)),
                  child: Text(_t(context, 'Pair', '配对')),
                ),
              ),
          ],
          const Divider(height: 24),
          Text(_t(context, 'Manual address pairing', '手动输入地址配对'),
              style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 8),
          TextField(
            key: const ValueKey('computer-address'),
            controller: _computerAddress,
            keyboardType: TextInputType.url,
            autocorrect: false,
            decoration: InputDecoration(
              labelText: _t(context, 'Mac address', 'Mac 地址'),
              hintText: 'https://192.168.1.x:19010',
              border: AppShape.input,
            ),
          ),
          const SizedBox(height: 8),
          _pairingInput(context, _computerCode, _codeFocus, _invalidCode,
              () => unawaited(_connectComputer()),
              () { if (_invalidCode) setState(() => _invalidCode=false); }),
          const SizedBox(height: 8),
          FilledButton.icon(
            onPressed: _computerConnecting ? null : () => _connectComputer(),
            icon: _computerConnecting
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2))
                : const AppIcon(Icons.link, size: 18),
            label: Text(_computerConnecting
                ? _t(context, 'Connecting…', '连接中…')
                : _t(context, 'Connect and verify', '连接并验证')),
          ),
        ]),
      ),
    );
  }

  Widget _localPairingCard(BuildContext context, ColorScheme scheme) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(_t(context, 'A one-time code', '一次性配对码'),
                style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 6),
            Text(
                _mac ? _t(context,
                    'Scan this code in Moze on your phone. Manage collaboration access on the phone after pairing.',
                    '用手机上的 Moze 扫码配对。持久协同权限在手机上单独设置。')
                : _t(
                    context,
                    'Open Moze on the other device and enter this code. The code belongs to this workspace and expires on its own.',
                    '在另一台设备上打开 Moze 并输入这个配对码。配对码只属于当前工作区，到期自动失效。'),
                style: Theme.of(context).textTheme.bodySmall),
            const SizedBox(height: 12),
            // Only the web-session API implements a scope selector. A Mac
            // Companion pairing has its own per-phone authorization model.
            if (!_mac) ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 332),
              child: SurfaceScope(
                level: SurfaceLevel.card,
                child: LayoutBuilder(builder: (context, bounds) {
                  final options = [
                    ('admin', _t(context, 'Full control', '完全控制')),
                    ('chat', _t(context, 'Chat only', '仅聊天')),
                  ];
                  void choose(String value) => setState(() => _scope = value);

                  // Do not scroll a less privileged option out of sight.
                  final scale = MediaQuery.textScalerOf(context).scale(15) / 15;
                  if (bounds.maxWidth < 224 * scale) {
                    return RadioGroup<String>(
                      groupValue: _scope,
                      onChanged: (value) {
                        if (value != null) choose(value);
                      },
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          for (final (value, label) in options)
                            RadioListTile<String>(
                              contentPadding: EdgeInsets.zero,
                              title: Text(label),
                              value: value,
                            ),
                        ],
                      ),
                    );
                  }
                  return SegmentedControl<String>(
                    segments: options,
                    value: _scope,
                    onChanged: choose,
                  );
                }),
              ),
            ),
            if (!_mac) const SizedBox(height: 12),
            FilledButton.icon(
              key: const ValueKey('create-pairing-offer'),
              onPressed: _creating || _registryUnavailable || _changingPhone ||
                      (_mac && !_phoneAccessEnabled) || _busyOffer != null || _phoneAccessBusy
                  ? null : _create,
              icon: _creating
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : const AppIcon(Icons.add_link, size: 18),
              label: Text(_creating
                  ? _t(context, 'Creating…', '正在创建…')
                  : _phoneAccessSupported
                      ? _t(context, 'Show pairing QR', '显示配对二维码')
                      : _t(context, 'Create pairing code', '创建配对码')),
            ),
            if (_host.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Text(
                    _t(context, 'Same Wi-Fi: open $_host',
                        '同一 Wi-Fi：打开 $_host'),
                    style: Theme.of(context)
                        .textTheme
                        .labelSmall
                        ?.copyWith(color: scheme.onSurfaceVariant)),
              ),
          ],
        ),
      ),
    );
  }

  Widget _offerCard(BuildContext context, Map<String, Object?> offer) {
    final scheme = Theme.of(context).colorScheme;
    final code = '${offer['code'] ?? ''}';
    final url = '${offer['url'] ?? ''}'.trim();
    final hint = '${offer['hint'] ?? ''}'.trim();
    final qr = offer['qr'];
    final expiresAt = (offer['expiresAt'] as num?)?.toInt() ?? 0;
    final busy = _busyOffer == '${offer['id']}';
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 10, 10),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(
              child: Text(code,
                  style: Theme.of(context)
                      .textTheme
                      .headlineSmall
                      ?.copyWith(letterSpacing: 3)),
            ),
            IconButton(
              tooltip: _t(context, 'Copy code', '复制配对码'),
              onPressed: () => _copy(code),
              icon: const AppIcon(Icons.copy_all_outlined),
            ),
            if (busy)
              const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2))
            else
              IconButton(
                tooltip: _t(context, 'Cancel code', '取消配对码'),
                onPressed: () => _cancel(offer),
                icon: const AppIcon(Icons.close),
              ),
          ]),
          if (expiresAt > 0)
            Text(
                _t(context, 'Expires ${_expiry(expiresAt, context)}',
                    '有效期至 ${_expiry(expiresAt, context)}'),
                style: Theme.of(context).textTheme.labelSmall),
          if (qr is Uint8List) ...[
            const SizedBox(height: 12),
            Center(
              child: Container(
                color: Colors.white,
                padding: const EdgeInsets.all(10),
                child: Image.memory(
                  qr,
                  key: const ValueKey('mac-pairing-qr'),
                  width: 220,
                  height: 220,
                  gaplessPlayback: true,
                  filterQuality: FilterQuality.none,
                ),
              ),
            ),
          ],
          if (url.isNotEmpty && qr is! Uint8List) ...[
            const SizedBox(height: 8),
            Row(children: [
              Expanded(
                child: Text(url,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context)
                        .textTheme
                        .bodySmall
                        ?.copyWith(color: scheme.primary)),
              ),
              IconButton(
                tooltip: _t(context, 'Copy link', '复制链接'),
                onPressed: () => _copy(url),
                icon: const AppIcon(Icons.link),
              ),
            ]),
          ],
          if (hint.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(hint, style: Theme.of(context).textTheme.bodySmall),
            ),
        ]),
      ),
    );
  }

  Widget _macDesktopCard(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final desktop = _hostDesktop;
    final running = desktop['running'] == true;
    final screenGranted = desktop['screenRecording'] == true;
    final accessibilityGranted = desktop['accessibility'] == true;
    final width = (desktop['width'] as num?)?.toInt() ?? 0;
    final height = (desktop['height'] as num?)?.toInt() ?? 0;
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            AppIcon(Icons.desktop_windows_outlined,
                color: scheme.primary, size: 20),
            const SizedBox(width: 8),
            Expanded(
              child: Text(_t(context, 'Remote desktop permissions', '远程桌面权限'),
                  style: Theme.of(context).textTheme.titleMedium),
            ),
          ]),
          const SizedBox(height: 8),
          if (!running)
            Text(
              _t(context, 'The embedded desktop service is starting…',
                  '内嵌桌面服务正在启动，请稍后刷新。'),
              style: MozeStyle.metadata(context),
            )
          else ...[
            Wrap(spacing: 8, runSpacing: 6, children: [
              Chip(
                avatar: AppIcon(
                  screenGranted ? Icons.check_circle : Icons.warning_amber,
                  size: 16,
                  color: screenGranted ? scheme.primary : scheme.error,
                ),
                label: Text(_t(
                    context,
                    screenGranted ? 'Screen Recording: OK' : 'Screen Recording: Off',
                    screenGranted ? '屏幕录制：已授权' : '屏幕录制：未授权')),
                visualDensity: VisualDensity.compact,
              ),
              Chip(
                avatar: AppIcon(
                  accessibilityGranted
                      ? Icons.check_circle
                      : Icons.warning_amber,
                  size: 16,
                  color: accessibilityGranted ? scheme.primary : scheme.error,
                ),
                label: Text(_t(
                    context,
                    accessibilityGranted ? 'Accessibility: OK' : 'Accessibility: Off',
                    accessibilityGranted ? '辅助功能：已授权' : '辅助功能：未授权')),
                visualDensity: VisualDensity.compact,
              ),
              if (width > 0 && height > 0)
                Chip(
                  label: Text('$width × $height'),
                  visualDensity: VisualDensity.compact,
                ),
            ]),
            if (!screenGranted || !accessibilityGranted) ...[
              const SizedBox(height: 8),
              Wrap(spacing: 8, runSpacing: 6, children: [
                FilledButton.icon(
                  onPressed: () => unawaited(_requestHostPermissions()),
                  icon: const AppIcon(Icons.privacy_tip_outlined, size: 18),
                  label: Text(_t(context, 'Ask macOS for permission',
                      '让 macOS 弹授权请求')),
                ),
                TextButton.icon(
                  onPressed: () => unawaited(_loadPhoneAccessState()),
                  icon: const AppIcon(Icons.refresh, size: 18),
                  label: Text(_t(context, 'Refresh', '刷新')),
                ),
              ]),
            ],
          ],
        ]),
      ),
    );
  }

  Future<void> _requestHostPermissions() async {
    try {
      final result = await _frontend.invokeMapMethod<String, Object?>(
          'requestComputerDesktopPermissions', const {});
      if (!mounted) return;
      _notice('${result?['hint'] ?? _t(context, 'Permission prompt sent to macOS.', '已让 macOS 弹出授权请求。')}');
      await _loadPhoneAccessState();
    } on PlatformException catch (error) {
      if (!mounted) return;
      _notice(error.message ??
          _t(context, 'The permission request could not be shown.',
              '无法弹出授权请求。'));
    }
  }
}

// Whitespace is harmless. Never strip letters or truncate a seventh digit
// into a different, apparently valid pairing request.
String? _digits(String value) {
  final compact=value.replaceAll(RegExp(r'\s+'),'');
  return RegExp(r'^[0-9]{6}$').hasMatch(compact) ? compact : null;
}

Widget _pairingInput(BuildContext context, TextEditingController controller,
    FocusNode focus, bool invalid, VoidCallback submit, VoidCallback changed,
    {bool discovered=false}) => TextField(
  key: ValueKey(discovered ? 'discovered-pairing-code' : 'computer-pairing-code'),
  controller: controller,focusNode:focus,autofocus:discovered,
  keyboardType:TextInputType.number, autocorrect:false,enableSuggestions:false,
  inputFormatters:[FilteringTextInputFormatter.deny(RegExp(r'\s+'))],
  maxLength:6,maxLengthEnforcement: MaxLengthEnforcement.none,
  decoration: InputDecoration(
    labelText:discovered?_t(context,'6-digit pairing code','6 位配对码'):_t(context,'One-time pairing code','一次性配对码'),
    hintText:_t(context,'6-digit code','6 位配对码'),border:AppShape.input,counterText:'',
    errorText:invalid?_t(context,'Enter exactly six digits','请输入六位数字'):null,
  ),
  onChanged:(_)=>changed(),onSubmitted:(_)=>submit(),
);

class _PairCodeDialog extends StatefulWidget {
  const _PairCodeDialog({required this.name, required this.address});

  final String name;
  final String address;

  @override
  State<_PairCodeDialog> createState() => _PairCodeDialogState();
}

class _PairCodeDialogState extends State<_PairCodeDialog> {
  final TextEditingController _controller = TextEditingController();
  final _focus=FocusNode();
  bool _invalid=false;
  void _submit(){
    final code=_digits(_controller.text);
    if(code!=null) { Navigator.pop(context,code); return; }
    setState(()=>_invalid=true);
    _focus.requestFocus();
  }

  @override
  void dispose() {
    _focus.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      scrollable: true,
      title: Text(_t(context, 'Pair with ${widget.name}', '配对 ${widget.name}')),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        Align(
          alignment: Alignment.centerLeft,
          child: Text(
            _t(
                context,
                'Enter the 6-digit pairing code shown on ${widget.name} (${widget.address}).',
                '输入 ${widget.name} (${widget.address}) 上显示的 6 位配对码。'),
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ),
        const SizedBox(height: 12),
        _pairingInput(context,_controller,_focus,_invalid,_submit,
          (){if(_invalid) setState(()=>_invalid=false);},discovered:true),
      ]),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(_t(context, 'Cancel', '取消')),
        ),
        FilledButton(
          onPressed:_submit,
          child: Text(_t(context, 'Pair', '配对')),
        ),
      ],
    );
  }
}
