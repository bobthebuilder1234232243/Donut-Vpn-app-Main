import 'package:freezed_annotation/freezed_annotation.dart';

part 'core_stats.freezed.dart';
part 'core_stats.g.dart';

@freezed
class CoreStats with _$CoreStats {
  const CoreStats._();

  @JsonSerializable(fieldRename: FieldRename.kebab)
  const factory CoreStats({
    required int connectionsIn,
    required int connectionsOut,
    required int uplink,
    required int downlink,
    required int uplinkTotal,
    required int downlinkTotal,
  }) = _CoreStats;

  factory CoreStats.fromJson(Map<String, dynamic> json) => _$CoreStatsFromJson(json);
}
