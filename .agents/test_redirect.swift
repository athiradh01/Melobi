import Foundation

func testRedirect() async {
    let instance = "invidious.darkness.services"
    let videoId = "dQw4w9WgXcQ"
    let urlStr = "https://\(instance)/latest_version?id=\(videoId)&itag=140"
    guard let url = URL(string: urlStr) else {
        print("Invalid URL")
        return
    }
    
    let session = URLSession.shared
    var request = URLRequest(url: url)
    request.httpMethod = "HEAD"
    
    do {
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse {
            print("Status Code: \(http.statusCode)")
            print("Final URL: \(response.url?.absoluteString ?? "nil")")
            print("Content-Length: \(http.value(forHTTPHeaderField: "Content-Length") ?? "nil")")
        } else {
            print("Not an HTTP URL Response")
        }
    } catch {
        print("Error: \(error.localizedDescription)")
    }
}

await testRedirect()
