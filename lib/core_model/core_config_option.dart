import 'dart:convert';

import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:donutclub/core/model/optional_range.dart';
import 'package:donutclub/core/utils/json_converters.dart';
import 'package:donutclub/features/log/model/log_level.dart';
import 'package:donutclub/core_model/core_config_enum.dart';

part 'core_config_option.freezed.dart';
part 'core_config_option.g.dart';

@freezed
class CoreConfigOption with _$CoreConfigOption {
  const CoreConfigOption._();

  @JsonSerializable(fieldRename: FieldRename.kebab)
  const factory CoreConfigOption({
    required String region,
    required BalancerStrategy balancerStrategy,
    // required bool blockAds,
    required bool useXrayCoreWhenPossible,
    required bool executeConfigAsIs,
    required LogLevel logLevel,
    required bool resolveDestination,
    required IPv6Mode ipv6Mode,
    required String remoteDnsAddress,
    required DomainStrategy remoteDnsDomainStrategy,
    required String directDnsAddress,
    required DomainStrategy directDnsDomainStrategy,
    required int mixedPort,
    required int tproxyPort,
    required int directPort,
    required int redirectPort,
    required bool enableMixedPort,
    required bool enableTproxyPort,
    required bool enableDirectPort,
    required bool enableRedirectPort,
    required TunImplementation tunImplementation,
    required int mtu,
    required bool strictRoute,
    required String connectionTestUrl,
    @IntervalInSecondsConverter() required Duration urlTestInterval,
    required bool enableClashApi,
    required int clashApiPort,
    required bool enableTun,
    // required bool enableTunService,
    required bool setSystemProxy,
    // required bool bypassLan,
    required bool allowConnectionFromLan,
    required String lanSharingPassword,
    required bool enableFakeDns,
    // required bool enableDnsRouting,
    required bool independentDnsCache,
    required Map<String, dynamic> routeRule,
    // required CoreMuxOption mux,
    required CoreTlsTricks tlsTricks,
    required ChainStatus chainStatus,
    required CoreExtraSecurityOption extraSecurity,
    required CoreUnblockerOption unblocker,
  }) = _CoreConfigOption;

  String format() {
    const encoder = JsonEncoder.withIndent('  ');
    return encoder.convert(toJson());
  }

  factory CoreConfigOption.fromJson(Map<String, dynamic> json) => _$CoreConfigOptionFromJson(json);
}

@freezed
class CoreExtraSecurityOption with _$CoreExtraSecurityOption {
  @JsonSerializable(fieldRename: FieldRename.kebab)
  const factory CoreExtraSecurityOption({
    required ChainMode mode,
    required CoreExtraSecurityWarpOption warp,
    required CoreExtraSecurityPsiphonOption psiphon,
    required CoreExtraSecurityProfileOption profile,
  }) = _CoreExtraSecurityOption;

  factory CoreExtraSecurityOption.fromJson(Map<String, dynamic> json) => _$CoreExtraSecurityOptionFromJson(json);
}

@freezed
class CoreUnblockerOption with _$CoreUnblockerOption {
  @JsonSerializable(fieldRename: FieldRename.kebab)
  const factory CoreUnblockerOption({
    required ChainMode mode,
    required CoreUnblockerWarpOption warp,
    required CoreUnblockerPsiphonOption psiphon,
    required CoreUnblockerProfileOption profile,
  }) = _CoreUnblockerOption;

  factory CoreUnblockerOption.fromJson(Map<String, dynamic> json) => _$CoreUnblockerOptionFromJson(json);
}

@freezed
class CoreExtraSecurityWarpOption with _$CoreExtraSecurityWarpOption {
  @JsonSerializable(fieldRename: FieldRename.kebab)
  const factory CoreExtraSecurityWarpOption({required String licenseKey}) = _CoreExtraSecurityWarpOption;

  factory CoreExtraSecurityWarpOption.fromJson(Map<String, dynamic> json) =>
      _$CoreExtraSecurityWarpOptionFromJson(json);
}

@freezed
class CoreUnblockerWarpOption with _$CoreUnblockerWarpOption {
  @JsonSerializable(fieldRename: FieldRename.kebab)
  const factory CoreUnblockerWarpOption({
    required String licenseKey,
    required String cleanIp,
    required int cleanPort,
    @OptionalRangeJsonConverter() required OptionalRange noise,
    @OptionalRangeJsonConverter() required OptionalRange noiseSize,
    @OptionalRangeJsonConverter() required OptionalRange noiseDelay,
    required String noiseMode,
  }) = _CoreUnblockerWarpOption;

  factory CoreUnblockerWarpOption.fromJson(Map<String, dynamic> json) => _$CoreUnblockerWarpOptionFromJson(json);
}

@freezed
class CoreExtraSecurityPsiphonOption with _$CoreExtraSecurityPsiphonOption {
  @JsonSerializable(fieldRename: FieldRename.kebab)
  const factory CoreExtraSecurityPsiphonOption({required PsiphonRegion region, required String conduitPairingId}) =
      _CoreExtraSecurityPsiphonOption;

  factory CoreExtraSecurityPsiphonOption.fromJson(Map<String, dynamic> json) =>
      _$CoreExtraSecurityPsiphonOptionFromJson(json);
}

@freezed
class CoreUnblockerPsiphonOption with _$CoreUnblockerPsiphonOption {
  @JsonSerializable(fieldRename: FieldRename.kebab)
  const factory CoreUnblockerPsiphonOption({required PsiphonRegion region, required String conduitPairingId}) =
      _CoreUnblockerPsiphonOption;

  factory CoreUnblockerPsiphonOption.fromJson(Map<String, dynamic> json) =>
      _$CoreUnblockerPsiphonOptionFromJson(json);
}

@freezed
class CoreExtraSecurityProfileOption with _$CoreExtraSecurityProfileOption {
  @JsonSerializable(fieldRename: FieldRename.kebab)
  const factory CoreExtraSecurityProfileOption({required String? id}) = _CoreExtraSecurityProfileOption;

  factory CoreExtraSecurityProfileOption.fromJson(Map<String, dynamic> json) =>
      _$CoreExtraSecurityProfileOptionFromJson(json);
}

@freezed
class CoreUnblockerProfileOption with _$CoreUnblockerProfileOption {
  @JsonSerializable(fieldRename: FieldRename.kebab)
  const factory CoreUnblockerProfileOption({required String? id}) = _CoreUnblockerProfileOption;

  factory CoreUnblockerProfileOption.fromJson(Map<String, dynamic> json) =>
      _$CoreUnblockerProfileOptionFromJson(json);
}

// @freezed
// class CoreMuxOption with _$CoreMuxOption {
//   @JsonSerializable(fieldRename: FieldRename.kebab)
//   const factory CoreMuxOption({
//     required bool enable,
//     required bool padding,
//     required int maxStreams,
//     required MuxProtocol protocol,
//   }) = _CoreMuxOption;

//   factory CoreMuxOption.fromJson(Map<String, dynamic> json) => _$CoreMuxOptionFromJson(json);
// }

@freezed
class CoreTlsTricks with _$CoreTlsTricks {
  @JsonSerializable(fieldRename: FieldRename.kebab)
  const factory CoreTlsTricks({
    required bool enableFragment,
    @OptionalRangeJsonConverter() required OptionalRange fragmentSize,
    @OptionalRangeJsonConverter() required OptionalRange fragmentSleep,
    required bool mixedSniCase,
    required bool enablePadding,
    @OptionalRangeJsonConverter() required OptionalRange paddingSize,
  }) = _CoreTlsTricks;

  factory CoreTlsTricks.fromJson(Map<String, dynamic> json) => _$CoreTlsTricksFromJson(json);
}
