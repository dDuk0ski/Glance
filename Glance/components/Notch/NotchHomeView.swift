//
//  NotchHomeView.swift
//  Glance
//
//  Originally from boring.notch (Hugo Persson et al.); music, calendar and
//  camera content removed. The home tab now hosts the Glance chat.
//

import SwiftUI

struct NotchHomeView: View {
    @EnvironmentObject var vm: BoringViewModel

    var body: some View {
        ChatView()
            .transition(.asymmetric(insertion: .opacity.combined(with: .move(edge: .top)), removal: .opacity))
            .blur(radius: vm.notchState == .closed ? 30 : 0)
    }
}
