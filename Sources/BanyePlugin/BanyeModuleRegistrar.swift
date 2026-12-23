import Foundation
import GnoixPluginKit

@MainActor
public enum BanyeModuleRegistrar: GnoixModuleRegistrar {
    public static var registrationOrder: Int { 51 }

    public static func register(routing: GnoixHostRouting) {
        GnoixRouterAccess.router = routing
        registerModule()
    }

    public static func registerModule() {
        ModuleRegistry.shared.register(
            RegisteredModule(
                descriptor: BanyeModule.descriptor,
                capabilities: BanyeModule.capabilities,
                makeModule: { BanyeModule() }
            )
        )
    }
}
