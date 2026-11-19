//
//  viisionApp.swift
//  viision
//
//  Created by neasmith on 30/10/26.
//

import SwiftUI

@main
struct viisionApp: App {
    init() {
        // Незаконченная запись продолжается сразу при запуске — ещё до экрана: пока запись идёт,
        // iOS может запустить приложение в фоне, и места должны писаться дальше.
        _ = RideRecorder.shared
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
