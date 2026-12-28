// SPDX-License-Identifier: AGPL-3.0-or-later
import PhotosUI
import SwiftUI

struct BikeView: View {
    @EnvironmentObject private var model: DashModel
    @State private var scanning = false
    @State private var confirm = false
    @AppStorage("bikeName") private var name = ""

    var body: some View {
        Form {
            if let bike = model.bike {
                Section {
                    LabeledContent(tr("Wi-Fi"), value: bike.ssid)
                    Button(tr("Copy Wi-Fi password")) { copy(bike.password) }
                } footer: { Text(tr("Join this network once in the iPhone settings under Wi-Fi and leave “Auto-Join” switched on.")) }
                Section {
                    Button(tr("Scan again")) { scanning = true }
                    Button(tr("Remove bike"), role: .destructive) { confirm = true }
                }
            } else {
                Button(tr("Scan the QR code on the display")) { scanning = true }
            }
            Section { LabeledContent(tr("Name")) { TextField(model.bikeName, text: $name).multilineTextAlignment(.trailing).autocorrectionDisabled() } }
            Section { LabeledContent(tr("Status"), value: model.status) }
            Section { NavigationLink(tr("Look for vehicle data")) { BikeScanView() } } footer: { Text(tr("Checks over Bluetooth whether the bike shares readings of its own.")) }
        }
        .navigationTitle(tr("Motorcycle"))
        .onChange(of: name) { model.objectWillChange.send() }
        .sheet(isPresented: $scanning) { ScanSheet() }
        .confirmationDialog(tr("Remove bike?"), isPresented: $confirm, titleVisibility: .visible) {
            Button(tr("Remove"), role: .destructive) { model.forget() }
        } message: { Text(tr("The stored Wi-Fi credentials will be deleted. After that you have to scan the QR code again.")) }
    }

    private func copy(_ text: String) {
        UIPasteboard.general.setItems([["public.utf8-plain-text": text]],
                                      options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)])
    }
}

struct ScanSheet: View {
    @EnvironmentObject private var model: DashModel
    @Environment(\.dismiss) private var dismiss
    @State private var photo: PhotosPickerItem?

    var body: some View {
        NavigationStack {
        ScannerView { if model.scanned($0) { dismiss() } }
            .ignoresSafeArea()
            .overlay(alignment: .bottom) {
                VStack(spacing: 14) {
                    Text(model.scanError ?? tr("Point the camera at the QR code on the display. Tap to focus."))
                        .multilineTextAlignment(.center)
                        .padding().background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
                    PhotosPicker(tr("Read QR code from a photo"), selection: $photo, matching: .images)
                        .buttonStyle(.main)
                }
                .padding(.horizontal, 20).padding(.bottom, 40)
            }
            .onChange(of: photo) { _, item in
                guard let item else { return }
                photo = nil
                Task { await read(item) }
            }
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(tr("Cancel")) { dismiss() } } }
        }
    }

    private func read(_ item: PhotosPickerItem) async {
        guard let data = try? await item.loadTransferable(type: Data.self) else {
            model.scanError = tr("The photo could not be loaded.")
            return
        }
        let codes = await PhotoQR.read(data)
        if codes.isEmpty { model.scanError = tr("No QR code was found in the photo.") }
        for code in codes where model.scanned(code) { return dismiss() }
    }
}

struct LogExport: Transferable {
    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .plainText) { _ in
            let cast = Group.store.string(forKey: "castLog").map { "\n\n==== Last broadcast ====\n" + $0 } ?? ""
            return Data((LogBus.shared.text + cast).utf8)
        }
        .suggestedFileName("CFDash-log.txt")
    }
}
