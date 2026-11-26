import DexBarCore
import SwiftUI

struct PopoverRootView: View {
    @Bindable var store: DexStore

    var body: some View {
        VStack(spacing: 0) {
            HeaderView(store: store)
                .padding(.horizontal, 14)
                .padding(.top, 14)
                .padding(.bottom, 10)

            SearchBarView(
                text: $store.searchText,
                onSubmit: {
                    if let first = store.filteredApps.first {
                        store.launchApp(first)
                    }
                }
            )
            .padding(.horizontal, 14)
            .padding(.bottom, 12)

            if store.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               !store.pinnedApps.isEmpty {
                PinnedAppsView(store: store)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 12)

                Divider()
                    .opacity(0.45)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 10)
            }

            AppListView(store: store)
                .padding(.horizontal, 14)

            if let msg = store.statusMessage {
                Text(msg)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.horizontal, 14)
                    .padding(.top, 4)
            }

            Divider()
                .opacity(0.45)
                .padding(.top, 8)

            FooterView(store: store)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
        }
        .frame(width: 356, height: 536)
        .background(.ultraThinMaterial)
        .onAppear {
            store.setPopoverVisible(true)
        }
        .onDisappear {
            store.setPopoverVisible(false)
        }
    }
}
