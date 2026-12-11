"""Quick LookのHTMLサムネイル生成中にループバックへ届いたHTTP要求を数える。"""

import subprocess
from http.client import HTTPConnection
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
from tempfile import TemporaryDirectory
from threading import Thread


def main():
    requests = []

    class Handler(BaseHTTPRequestHandler):
        def parse_request(self):
            if not super().parse_request():
                return False
            requests.append((self.command, self.path))
            return True

        def do_GET(self):
            self.send_response(204)
            self.end_headers()

    build = Path(__file__).resolve().parents[1] / ".build"
    build.mkdir(exist_ok=True)
    with TemporaryDirectory(dir=build) as scratch, HTTPServer(("127.0.0.1", 0), Handler) as server:
        worker = Thread(target=server.serve_forever)
        worker.start()
        try:
            connection = HTTPConnection("127.0.0.1", server.server_port, timeout=5)
            connection.request("GET", "/control")
            if connection.getresponse().status != 204 or requests != [("GET", "/control")]:
                raise RuntimeError("HTTP要求の計測を開始できません")
            connection.close()
            folder = Path(scratch)
            html = folder / "probe.html"
            origin = f"http://127.0.0.1:{server.server_port}"
            html.write_text(f"""<!doctype html><link rel="stylesheet" href="{origin}/stylesheet">
                <style>body {{ background-image: url('{origin}/background') }}</style>
                <h1>Preview</h1><img alt="remote" src="{origin}/image">
                <script>new Image().src = '{origin}/script';</script>""", encoding="utf-8")
            subprocess.run(["qlmanage", "-t", "-o", scratch, str(html)], check=True, timeout=30)
            output = folder / "probe.html.png"
            if not output.is_file() or output.stat().st_size == 0:
                raise RuntimeError("Quick Lookのサムネイルがありません")
        finally:
            server.shutdown()
            worker.join()
    print(f"GET /control: {requests.count(('GET', '/control'))}, thumbnail HTTP requests: {len(requests) - 1}")
    if requests != [("GET", "/control")]:
        raise RuntimeError(f"Quick LookからHTTP要求を受けました: {requests[1:]}")


if __name__ == "__main__":
    main()
