import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_contract/adele_contract.dart';
import 'package:plugin_runtime/plugin_runtime.dart';
import 'package:resource_inspector_contract/resource_inspector_contract.dart';

ProviderBinding resourceBinding({
  AdeleRequestChannel? channel,
  bool Function()? isAvailable,
}) {
  final CapabilityRegistry registry = CapabilityRegistry();
  registry.register(
    provider: ProviderDescriptor(
      id: basicResourceInspectorProviderId,
      capability: resourceInspectCapability,
      pluginId: 'dev.adele.resource-inspector.basic-plugin',
      displayName: 'Basic Inspector',
      serviceId: resourceInspectorServiceId,
    ),
    endpoint: AdeleRequestChannelEndpoint(
      channel: channel ?? UnusedResourceChannel(),
      serviceId: resourceInspectorServiceId,
      isAvailable: isAvailable ?? () => true,
    ),
  );
  return registry.resolve(resourceInspectCapability);
}

final class UnusedResourceChannel implements AdeleRequestChannel {
  int requestCount = 0;

  @override
  Future<Object?> request(String method, Map<String, Object?> payload) async {
    requestCount++;
    throw StateError('Unused.');
  }
}
