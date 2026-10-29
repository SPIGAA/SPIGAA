import json
import re
from urllib.parse import parse_qsl, urlencode, urlsplit, urlunsplit
from mitmproxy import http

# Path to your output file
LOG_FILE = "organized_traffic.jsonl"
SENSITIVE_HEADERS = {"authorization", "cookie", "set-cookie", "proxy-authorization"}
SENSITIVE_QUERY_KEYS = {
    "code", "key", "token", "access_token", "refresh_token", "password", "senha",
    "username", "usuario", "email", "user", "id", "iddiscente", "matricula", "idarquivo"
}


def safe_url(url: str) -> str:
    parts = urlsplit(url)
    query = urlencode([
        (key, "[REDACTED]" if key.lower() in SENSITIVE_QUERY_KEYS else value)
        for key, value in parse_qsl(parts.query, keep_blank_values=True)
    ])
    path = re.sub(
        r"(/v1/(?:matriculas|horarios|notas|discentes)/)\d+",
        r"\1[REDACTED]",
        parts.path,
        flags=re.IGNORECASE,
    )
    return urlunsplit((parts.scheme, parts.netloc, path, query, parts.fragment))


def safe_headers(headers) -> dict:
    return {
        key: "[REDACTED]" if key.lower() in SENSITIVE_HEADERS else value
        for key, value in headers.items()
    }

def response(flow: http.HTTPFlow) -> None:
    data = {
        "timestamp": flow.request.timestamp_start,
        "method": flow.request.method,
        "url": safe_url(flow.request.pretty_url),
        "host": flow.request.pretty_host,
        "status_code": flow.response.status_code if flow.response else None,
        "content_type": flow.response.headers.get("content-type", "") if flow.response else "",
        "request_headers": safe_headers(flow.request.headers),
        "response_headers": safe_headers(flow.response.headers) if flow.response else {}
    }
    
    with open(LOG_FILE, "a", encoding="utf-8") as f:
        f.write(json.dumps(data) + "\n")
