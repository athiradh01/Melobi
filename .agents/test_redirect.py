import urllib.request

def test_redirect():
    instance = "invidious.darkness.services"
    video_id = "dQw4w9WgXcQ"
    url = f"https://{instance}/latest_version?id={video_id}&itag=140"
    
    req = urllib.request.Request(url, method="HEAD")
    try:
        with urllib.request.urlopen(req) as response:
            print("Status Code:", response.status)
            print("Final URL:", response.url)
            print("Content-Length:", response.headers.get("Content-Length"))
    except Exception as e:
        print("Error:", str(e))

if __name__ == "__main__":
    test_redirect()
