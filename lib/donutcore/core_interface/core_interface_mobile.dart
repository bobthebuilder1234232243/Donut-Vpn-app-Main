import 'dart:async';
import 'dart:io';

import 'package:basic_utils/basic_utils.dart';
import 'package:flutter/services.dart';
import 'package:grpc/grpc.dart';
import 'package:donutclub/core/model/directories.dart';
import 'package:donutclub/core/utils/laststeam.dart';
import 'package:donutclub/donutcore/core_interface/core_interface.dart';
import 'package:donutclub/donutcore/core_interface/mtls_channel_cred.dart';
import 'package:donutclub/donutcore/generated/v2/hcore/hcore_service.pbgrpc.dart';
import 'package:donutclub/donutcore/generated/v2/hello/hello.pb.dart';
import 'package:donutclub/donutcore/generated/v2/hello/hello_service.pbgrpc.dart';
import 'package:donutclub/singbox/model/core_status.dart';

import 'package:donutclub/utils/utils.dart';
import 'package:loggy/loggy.dart';
import 'package:rxdart/rxdart.dart';

final _logger = Loggy('FFIDonutCoreService');

class CoreInterfaceMobile extends CoreInterface with InfraLogger {
  static const channelPrefix = "com.donutvpn.app";
  static const methodChannel = MethodChannel("$channelPrefix/method");
  static const statusChannel = EventChannel("$channelPrefix/service.status", JSONMethodCodec());
  static const alertsChannel = EventChannel("$channelPrefix/service.alerts", JSONMethodCodec());

  late Uint8List serverPublicKey;
  static final cert = CryptoUtils.generateEcKeyPair();

  /// Ports this build expects. The native side owns them (`CorePorts` in
  /// ios/Shared/FilePath.swift); `_resolvePorts()` reads them back over the
  /// method channel, logs any disagreement and dials the native values. Nothing
  /// here or in preferences may become a second source of truth: a stale port is
  /// exactly what produces "UNAVAILABLE ... Connection refused, port = <random>".
  static const expectedPortFront = 17078;
  static const expectedPortBack = 17079;

  int _portFront = expectedPortFront;
  int _portBack = expectedPortBack;
  bool _portsResolved = false;

  bool _isBgClientAvailable = false;
  bool _debug = false;

  late LastStream<CoreStatus> _status;
  @override
  Future<String> setup(Directories directories, bool debug, int mode) async {
    final channelOption = [1, 2].contains(mode)
        ? MTLSChannelCredentials(serverPublicKey: serverPublicKey, clientKey: cert)
        : const ChannelCredentials.insecure();
    _debug = debug;
    await _resolvePorts();
    // Port invariant: a build that resolves anything other than 17078/17079 here
    // is stale or misconfigured. The native side rejects it too, but naming the
    // source here beats a gRPC UNAVAILABLE on a random port later. Logged rather
    // than asserted so a debug build never dies on it.
    if (_portFront != expectedPortFront || _portBack != expectedPortBack) {
      loggy.warning("[DonutVPN] ASSERT: unexpected core ports $_portFront/$_portBack "
          "(expected $expectedPortFront/$expectedPortBack)");
    }

    var helloClient = _helloClient(channelOption);
    final status = statusChannel.receiveBroadcastStream().map(CoreStatus.fromEvent);
    final alerts = alertsChannel.receiveBroadcastStream().map(CoreStatus.fromEvent);

    _status = LastStream(ValueConnectableStream(Rx.merge([status, alerts])).autoConnect());
    try {
      await helloClient.sayHello(HelloRequest(name: "test"));
      loggy.info("core is already started!");
    } catch (e) {
      //core is not started yet
      loggy.info("[DonutVPN] front core not reachable on 127.0.0.1:$_portFront ($e); starting it");

      final setupResult = await methodChannel.invokeMethod("setup", {
        "baseDir": directories.baseDir.path,
        "workingDir": directories.workingDir.path,
        "tempDir": directories.tempDir.path,
        "grpcPort": _portFront,
        "mode": mode,
        "debug": debug,
      });
      _checkReportedPort(setupResult, dialed: _portFront, label: "front", onAdopt: (port) => _portFront = port);
      helloClient = _helloClient(channelOption);
      try {
        final res = await helloClient.sayHello(HelloRequest(name: "test"));
        loggy.info(res.toString());
      } catch (e) {
        loggy.error("[DonutVPN] gRPC dial failed on 127.0.0.1:$_portFront: $e");
        rethrow;
      }
    }

    // serverPublicKey = await methodChannel.invokeMethod<Uint8List>("get_grpc_server_public_key") ?? Uint8List.fromList([]);
    // await methodChannel.invokeMethod(
    //   "add_grpc_client_public_key",
    //   {
    //     "clientPublicKey": ascii.encode(CryptoUtils.encodeEcPublicKeyToPem(cert.publicKey as ECPublicKey)),
    //   },
    // );
    // serverPublicKey = X509Utils.x509CertificateFromPem(String.fromCharCodes(serverPublicKey));
    // var chanelOption = ChannelOptions(
    //   credentials: MTLSChannelCredentials(serverPublicKey: serverPublicKey, clientPrivateKey: cert.privateKey as ECPrivateKey),
    // );
    fgClient = CoreClient(_coreChannel(_portFront, channelOption));

    bgClient = CoreClient(_coreChannel(_portBack, channelOption));
    loggy.info("[DonutVPN] grpc clients dial front=127.0.0.1:$_portFront back=127.0.0.1:$_portBack");
    // await start("/sdcard/Android/data/app.donutvpn.com/files/configs/cdc633e9-8cfc-4a67-948d-009f779a5c91.json", "donutvpn");
    return "";
  }

  ClientChannel _coreChannel(int port, ChannelCredentials credentials) {
    return ClientChannel(
      '127.0.0.1',
      port: port,
      options: ChannelOptions(credentials: credentials),
    );
  }

  HelloClient _helloClient(ChannelCredentials credentials) {
    return HelloClient(_coreChannel(_portFront, credentials));
  }

  /// Reads the ports the native side actually uses. A failure here is not fatal:
  /// the build defaults are logged and used, so a channel hiccup cannot stop the
  /// app, but the log names which port was dialled when a connection is refused.
  Future<void> _resolvePorts() async {
    if (_portsResolved) return;
    try {
      final raw = await methodChannel.invokeMethod<dynamic>("grpc_ports");
      if (raw is Map) {
        final front = (raw["front"] as num?)?.toInt();
        final back = (raw["back"] as num?)?.toInt();
        if (front != null && front > 0 && front <= 65535) _portFront = front;
        if (back != null && back > 0 && back <= 65535) _portBack = back;
      } else {
        loggy.warning("[DonutVPN] native grpc_ports returned ${raw.runtimeType}; assuming "
            "$expectedPortFront/$expectedPortBack");
      }
    } catch (e) {
      loggy.warning("[DonutVPN] could not read native grpc ports, assuming "
          "$expectedPortFront/$expectedPortBack: $e");
    }
    _portsResolved = true;
    if (_portFront != expectedPortFront || _portBack != expectedPortBack) {
      loggy.warning("[DonutVPN] native ports $_portFront/$_portBack differ from Dart defaults "
          "$expectedPortFront/$expectedPortBack; dialling the native values");
    }
    loggy.info("[DonutVPN] dialing grpc front=127.0.0.1:$_portFront back=127.0.0.1:$_portBack");
  }

  /// Asserts (in the log) that the port just dialled is the one the native side
  /// reports as bound, and adopts the reported value if they disagree so the next
  /// attempt cannot repeat a dial at a dead port.
  void _checkReportedPort(
    dynamic result, {
    required int dialed,
    required String label,
    required void Function(int port) onAdopt,
  }) {
    final reported = result is Map ? (result["grpcPort"] as num?)?.toInt() : null;
    if (reported == null || reported <= 0) {
      loggy.warning("[DonutVPN] native $label did not report a bound port; dialing $dialed");
      return;
    }
    if (reported != dialed) {
      loggy.warning("[DonutVPN] ASSERT: dialed port $dialed != native reported $label port $reported");
      onAdopt(reported);
      return;
    }
    loggy.info("[DonutVPN] $label dial port matches native bound port $reported");
  }

  @override
  Future<CoreStatus> setupBackground(String path, String name) async {
    // if (!await waitUntilPort(portBack, false, stop)) return const CoreStatus.stopped(alert: CoreAlert.createService);
    if (!await stop()) return const CoreStatus.stopped(alert: CoreAlert.createService);
    _status.clean();
    if (_portBack != expectedPortBack) {
      loggy.warning("[DonutVPN] ASSERT: unexpected background port $_portBack "
          "(expected $expectedPortBack)");
    }
    final startResult = await methodChannel.invokeMethod("start", {
      "path": path,
      "name": name,
      "grpcPort": _portBack,
      "startBg": true,
      "debug": _debug,
    });
    _checkReportedPort(startResult, dialed: _portBack, label: "service-mode", onAdopt: (port) => _portBack = port);

    _isBgClientAvailable = true;
    loggy.info("Waiting for starting core on 127.0.0.1:$_portBack");
    for (var i = 0; i < 20; i++) {
      try {
        final res = await _status.get(timeout: const Duration(seconds: 1));

        switch (res) {
          case CoreStarted():
            break;
          case CoreStopped():
            if (res.alert != null) {
              return res;
            }

          case CoreStopping():
          // return res;
          case CoreStarting():
        }
        await Future.delayed(const Duration(milliseconds: 200));
      } on TimeoutException {
        // just retry
      }
    }
    loggy.info("Waiting for starting core finished");

    if (!await waitUntilPort(_portBack, true, null, maxTry: 10)) {
      await stopMethodChannel();
      return const CoreStatus.stopped(alert: CoreAlert.startService, message: "starting background core...");
    }
    return const CoreStarted();
  }

  @override
  Future<bool> stop() async {
    await stopMethodChannel();
    if (!await waitUntilPort(_portBack, false, null, maxTry: 10)) {
      return false;
    }

    _isBgClientAvailable = false;
    return true;
  }

  Future stopMethodChannel() async {
    await methodChannel.invokeMethod("stop");
  }

  @override
  Future<bool> isBgClientAvailable() async {
    return _isBgClientAvailable;
  }

  @override
  Future<bool> resetTunnel() async {
    await methodChannel.invokeMethod("reset");
    return true;
  }

  @override
  Future<bool> isActiveFg() async {
    return await isPortOpen("127.0.0.1", _portFront);
  }

  @override
  Future<bool> isActiveBg() async {
    return await isPortOpen("127.0.0.1", _portBack);
  }
}

Future<bool> waitUntilPort(
  int portNumber,
  bool isOpen,
  Future Function()? callFunctionAfterEachFail, {
  int maxTry = 10,
}) async {
  for (var i = 0; i < maxTry; i++) {
    if (await isPortOpen("127.0.0.1", portNumber) == isOpen) {
      return true;
    }
    if (callFunctionAfterEachFail != null) {
      await callFunctionAfterEachFail();
    }

    await Future.delayed(const Duration(milliseconds: 200));
  }
  return false;
}

Future<bool> isPortOpen(String host, int port, {Duration timeout = const Duration(milliseconds: 300)}) async {
  try {
    final socket = await Socket.connect(host, port, timeout: timeout);
    await socket.close();
    return true;
  } on SocketException catch (_) {
    return false;
  } catch (_) {
    return false;
  }
}
