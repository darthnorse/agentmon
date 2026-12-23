import AgentMonCore
import SwiftUI

public struct RootView: View {
    public init() {}

    public var body: some View {
        Text(AgentMon.name)
            .preferredColorScheme(.dark)
    }
}
