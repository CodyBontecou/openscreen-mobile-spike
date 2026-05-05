import SwiftUI

struct ContentView: View {
    @State private var pickedURL: URL?
    @State private var showingPicker = false

    var body: some View {
        ZStack {
            if let pickedURL {
                EditorView(sourceURL: pickedURL) {
                    self.pickedURL = nil
                }
                .transition(.move(edge: .trailing))
            } else {
                landingView
            }
        }
        .animation(.easeInOut(duration: 0.2), value: pickedURL)
    }

    private var landingView: some View {
        ZStack {
            LinearGradient(
                colors: [Color(red: 0.05, green: 0.10, blue: 0.20), .black],
                startPoint: .top, endPoint: .bottom
            )
            .ignoresSafeArea()

            VStack(spacing: 18) {
                Spacer()

                VStack(spacing: 6) {
                    Text("OpenScreen Mobile")
                        .font(.title.bold())
                        .foregroundStyle(.white)
                    Text("CapCut-lite editor on a custom Metal compositor")
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.7))
                        .multilineTextAlignment(.center)
                }

                Spacer()

                Button {
                    showingPicker = true
                } label: {
                    Label("Pick Video", systemImage: "video.badge.plus")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
                .buttonStyle(.borderedProminent)
                .tint(.white)
                .foregroundStyle(.black)
                .padding(.horizontal, 24)
                .padding(.bottom, 32)
            }
        }
        .sheet(isPresented: $showingPicker) {
            VideoPicker { url in
                showingPicker = false
                guard let url else { return }
                pickedURL = url
            }
        }
    }
}
