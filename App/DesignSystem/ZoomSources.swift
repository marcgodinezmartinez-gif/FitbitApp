import SwiftUI

/// De dónde sale cada pantalla de detalle: la esfera o la tarjeta que tocas crece hasta ocuparla.
struct ZoomSources {
    /// Los destinos que tienen de dónde salir en esta pila. Los demás entran por la derecha, como siempre.
    final class Routes { var all: Set<DetailRoute> = [] }

    var namespace: Namespace.ID
    var routes: Routes
}

extension EnvironmentValues {
    @Entry var zoomSources: ZoomSources? = nil
}

private struct ZoomSource: ViewModifier {
    let route: DetailRoute
    @Environment(\.zoomSources) private var sources

    func body(content: Content) -> some View {
        if let sources {
            content.matchedTransitionSource(id: route, in: sources.namespace).onAppear { sources.routes.all.insert(route) }
        } else {
            content
        }
    }
}

private struct DetailDestinations: ViewModifier {
    @Namespace private var namespace
    @State private var routes = ZoomSources.Routes()

    func body(content: Content) -> some View {
        content
            .environment(\.zoomSources, ZoomSources(namespace: namespace, routes: routes))
            .navigationDestination(for: DetailRoute.self) { route in
                if routes.all.contains(route) {
                    DetailDestination(route: route).navigationTransition(.zoom(sourceID: route, in: namespace))
                } else {
                    DetailDestination(route: route)
                }
            }
    }
}

extension View {
    /// El destino `route` se abre creciendo desde esta vista.
    func zoomSource(_ route: DetailRoute) -> some View { modifier(ZoomSource(route: route)) }

    /// Registra todos los destinos de detalle en una pila de navegación.
    func detailDestinations() -> some View { modifier(DetailDestinations()) }
}
