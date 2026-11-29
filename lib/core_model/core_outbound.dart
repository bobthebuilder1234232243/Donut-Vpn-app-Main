import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:donutclub/core_model/core_proxy_type.dart';

part 'core_outbound.freezed.dart';
part 'core_outbound.g.dart';

@freezed
class CoreOutboundGroup with _$CoreOutboundGroup {
  @JsonSerializable(fieldRename: FieldRename.kebab)
  const factory CoreOutboundGroup({
    required String tag,
    @JsonKey(fromJson: _typeFromJson) required ProxyType type,
    required String selected,
    @Default([]) List<CoreOutboundGroupItem> items,
  }) = _CoreOutboundGroup;

  factory CoreOutboundGroup.fromJson(Map<String, dynamic> json) => _$CoreOutboundGroupFromJson(json);

  // factory CoreOutboundGroup.fromGrpc(OutboundGroup og) => _$CoreOutboundGroup(tag=og.tag, type=_keyMap[og.type]!, selected=og.selected, items=og.items.map((e) => CoreOutboundGroupItem.fromGRPC(e)).toList());
}

@freezed
class CoreOutboundGroupItem with _$CoreOutboundGroupItem {
  const CoreOutboundGroupItem._();

  @JsonSerializable(fieldRename: FieldRename.kebab)
  const factory CoreOutboundGroupItem({required String tag, required String type, required int urlTestDelay}) =
      _CoreOutboundGroupItem;

  factory CoreOutboundGroupItem.fromJson(Map<String, dynamic> json) => _$CoreOutboundGroupItemFromJson(json);
}

final Map<String, ProxyType> _keyMap = Map.fromEntries(ProxyType.values.map((e) => MapEntry(e.key, e)));

ProxyType _typeFromJson(dynamic type) => ProxyType.fromJson(type);
