//
//  APITestView.swift
//  411 Project
//
//  Created by Larry on 11/8/26.
//


import SwiftUI

struct APITestView: View {
    private let urlString = "https://larrylin202.github.io/pokemon-card-api/api_data/prices/sv06_prices.json"

    @State private var statusCode: Int?
    @State private var responseText = "Tap Send Request to call the API."
    @State private var isLoading = false

    var body: some View {
        Form {
            Section("Request") {
                LabeledContent("Method", value: "GET")
                Text(urlString)
                    .font(.caption.monospaced())
                Button(isLoading ? "Sending…" : "Send Request") {
                    Task { await sendRequest() }
                }
                .disabled(isLoading)
            }

            Section("Response") {
                if let statusCode {
                    LabeledContent("Status", value: "\(statusCode)")
                }
                Text(responseText)
                    .font(.caption.monospaced())
            }
        }
        .navigationTitle("API Test")
    }

    private func sendRequest() async {
        isLoading = true
        defer { isLoading = false }

        var request = URLRequest(url: URL(string: urlString)!)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalCacheData

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            statusCode = (response as? HTTPURLResponse)?.statusCode

            // Re-format the JSON with line breaks so it's readable on screen
            var text = String(decoding: data, as: UTF8.self)
            if let object = try? JSONSerialization.jsonObject(with: data),
               let pretty = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]) {
                text = String(decoding: pretty, as: UTF8.self)
            }
            responseText = String(text.prefix(800)) + (text.count > 800 ? "\n…" : "")
        } catch {
            responseText = "Error: \(error.localizedDescription)"
        }
    }
}