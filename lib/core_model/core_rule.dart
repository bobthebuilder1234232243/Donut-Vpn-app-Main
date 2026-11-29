import 'package:freezed_annotation/freezed_annotation.dart';

part 'core_rule.freezed.dart';
part 'core_rule.g.dart';

@freezed
class CoreRule with _$CoreRule {
  const CoreRule._();

  @JsonSerializable(fieldRename: FieldRename.kebab)
  const factory CoreRule({
    String? ruleSetUrl,
    String? domains,
    String? ip,
    String? port,
    String? protocol,
    @Default(RuleNetwork.tcpAndUdp) RuleNetwork network,
    @Default(RuleOutbound.proxy) RuleOutbound outbound,
  }) = _CoreRule;

  factory CoreRule.fromJson(Map<String, dynamic> json) => _$CoreRuleFromJson(json);
}

enum RuleOutbound { proxy, bypass, block }

@JsonEnum(valueField: 'key')
enum RuleNetwork {
  tcpAndUdp(""),
  tcp("tcp"),
  udp("udp");

  const RuleNetwork(this.key);

  final String? key;
}
