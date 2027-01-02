import SwiftUI
import TourKit

enum OfflineFormat {
    static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

/// "Download for offline" on the tour screen. States: not downloaded, downloading (progress + cancel),
/// downloaded (size + remove), needs purchase, failed.
struct OfflineControl: View {
    let tour: Tour
    @Environment(AppModel.self) private var model

    var body: some View {
        let state = model.offlineState(for: tour)
        let plan = model.offlinePlan(for: tour, language: model.language)

        VStack(alignment: .leading, spacing: 12) {
            content(state: state, plan: plan)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
        .padding(.horizontal, 22)
        .padding(.bottom, 28)
        .task { await model.offline.reconcile() }
    }

    @ViewBuilder
    private func content(state: OfflinePackState, plan: AudioDownloadPlan?) -> some View {
        let locked = plan?.isPartial ?? true

        if case .downloading(let value) = state {
            HStack {
                Label("Downloading…", systemImage: "arrow.down.circle").font(.system(size: 15, weight: .semibold))
                Spacer()
                Text(value.formatted(.percent.precision(.fractionLength(0)).locale(Formatters.locale))).font(.system(size: 14)).foregroundStyle(Ed.textMuted)
            }
            ProgressView(value: value).tint(Ed.accent)
            Button("Cancel") { model.cancelOfflineDownload(tour) }.buttonStyle(.ghost)
        } else if case .downloaded(let bytes) = state {
            Label("Available offline", systemImage: "checkmark.circle.fill")
                .font(.system(size: 15, weight: .semibold)).foregroundStyle(Ed.success)
            Text("\(OfflineFormat.size(bytes)) on this device").font(.system(size: 14)).foregroundStyle(Ed.textMuted)
            Button("Remove download") { model.removeOfflineDownload(tour) }.buttonStyle(.ghost)
        } else if locked {
            Label("Download for offline", systemImage: "arrow.down.circle")
                .font(.system(size: 15, weight: .semibold)).foregroundStyle(Ed.textStrong)
            Text("Unlock this tour to listen offline.").font(.system(size: 14)).foregroundStyle(Ed.textMuted)
        } else if case .needsPurchase = state {
            Label("Needs purchase or refresh", systemImage: "exclamationmark.circle")
                .font(.system(size: 15, weight: .semibold)).foregroundStyle(Ed.textStrong)
            Text("Your access couldn’t be confirmed. Check your purchase, then try again.")
                .font(.system(size: 14)).foregroundStyle(Ed.textMuted)
            Button("Try again") { model.downloadForOffline(tour) }.buttonStyle(.ghost)
        } else if case .failed(let failure) = state {
            if failure == .notEnoughSpace {
                Label("Not enough free space", systemImage: "exclamationmark.circle")
                    .font(.system(size: 15, weight: .semibold)).foregroundStyle(Ed.textStrong)
                Text("Free up some storage, then try again.").font(.system(size: 14)).foregroundStyle(Ed.textMuted)
            } else {
                Label("Download interrupted", systemImage: "exclamationmark.circle")
                    .font(.system(size: 15, weight: .semibold)).foregroundStyle(Ed.textStrong)
                Text("Check your connection, then try again.").font(.system(size: 14)).foregroundStyle(Ed.textMuted)
            }
            Button("Try again") { model.downloadForOffline(tour) }.buttonStyle(.ghost)
        } else {
            Label("Download for offline", systemImage: "arrow.down.circle")
                .font(.system(size: 15, weight: .semibold)).foregroundStyle(Ed.textStrong)
            if let plan { estimate(plan) }
            Button { model.downloadForOffline(tour) } label: {
                Label("Download", systemImage: "arrow.down.to.line")
            }
            .buttonStyle(.ghost)
        }
    }

    @ViewBuilder
    private func estimate(_ plan: AudioDownloadPlan) -> some View {
        let size = OfflineFormat.size(plan.estimatedBytes)
        if model.offline.allowsCellular {
            Text("About \(size)").font(.system(size: 14)).foregroundStyle(Ed.textMuted)
        } else {
            Text("About \(size) · Wi-Fi only").font(.system(size: 14)).foregroundStyle(Ed.textMuted)
        }
    }
}

/// Small download glyph on stops whose narration is saved on the device.
struct OfflineBadge: View {
    let stop: Stop
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.isAvailableOffline(stop) {
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 13)).foregroundStyle(Ed.success)
                .accessibilityLabel("Available offline")
        }
    }
}

/// Settings ▸ Downloads: what is saved, sizes, delete, delete all, and the cellular-data switch.
struct DownloadsSection: View {
    @Environment(AppModel.self) private var model
    @State private var confirmDeleteAll = false

    var body: some View {
        let records = model.offline.records

        Section {
            if records.isEmpty {
                Text("No downloaded tours yet.").foregroundStyle(Ed.textMuted)
            }
            ForEach(records) { record in
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(model.tour(id: record.tourId)?.title[record.language] ?? record.tourId)
                            .foregroundStyle(Ed.textStrong)
                        Text("\(record.language.nativeName) · \(OfflineFormat.size(record.bytes))")
                            .font(.footnote).foregroundStyle(Ed.textMuted)
                        if !record.complete {
                            Text("Download not finished").font(.footnote).foregroundStyle(Ed.textMuted)
                        }
                    }
                    Spacer()
                    Button {
                        model.offline.remove(tourId: record.tourId, language: record.language)
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Delete")
                }
                .swipeActions {
                    Button(role: .destructive) {
                        model.offline.remove(tourId: record.tourId, language: record.language)
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                }
            }
            if !records.isEmpty {
                LabeledContent("Total") { Text(OfflineFormat.size(model.offline.totalBytes)) }
                Button("Delete all", role: .destructive) { confirmDeleteAll = true }
                    .confirmationDialog("Delete all downloads?", isPresented: $confirmDeleteAll, titleVisibility: .visible) {
                        Button("Delete all", role: .destructive) { model.offline.removeAll() }
                    } message: {
                        Text("Tours will still stream when you’re online.")
                    }
            }
            Toggle("Use cellular data", isOn: Binding(
                get: { model.offline.allowsCellular },
                set: { model.offline.setAllowsCellular($0) }))
        } header: {
            Text("Downloads")
        } footer: {
            Text("Saved tours play without a connection. Downloads use Wi-Fi unless you allow cellular data.")
        }
        .task { await model.offline.reconcile() }
    }
}
