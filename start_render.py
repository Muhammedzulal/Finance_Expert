"""Render ucretsiz plani icin tek konteyner baslaticisi.

Ayni konteyner icinde:
  1. FastAPI backend (Render'in verdigi PORT uzerinde)
  2. AI worker (Groq API ile haber analizi)
  3. Scraper (haber ve fiyat senkronizasyonu)
calistirir. Backend kapanirsa konteyner kapanir; worker veya scraper
hata verirse API'yi dusurmeden yeniden baslatilir.
"""

import os
import signal
import subprocess
import sys
import time
import urllib.error
import urllib.request

PORT = os.environ.get("PORT", "10000")
LOCAL_BACKEND_URL = f"http://127.0.0.1:{PORT}"
HEALTH_URL = f"{LOCAL_BACKEND_URL}/health/db"


def _enabled(name: str, default: bool = True) -> bool:
    val = os.environ.get(name)
    if val is None:
        return default
    return val.strip().lower() not in {"0", "false", "no", "off"}


def _wait_for_backend(backend_proc: subprocess.Popen, timeout: int = 60) -> bool:
    deadline = time.time() + timeout
    while time.time() < deadline:
        if backend_proc.poll() is not None:
            return False
        try:
            with urllib.request.urlopen(HEALTH_URL, timeout=3) as resp:
                if resp.status == 200:
                    return True
        except (urllib.error.URLError, OSError):
            pass
        time.sleep(2)
    return False


def main() -> None:
    child_env = os.environ.copy()
    child_env.setdefault("BACKEND_URL", LOCAL_BACKEND_URL)
    child_env["PYTHONUNBUFFERED"] = "1"

    print(f"[render] FastAPI backend baslatiliyor (port {PORT})...", flush=True)
    backend = subprocess.Popen(
        [sys.executable, "-m", "uvicorn", "main:app", "--host", "0.0.0.0", "--port", PORT],
        cwd="/app/backend",
        env=child_env,
    )

    workers: dict[str, tuple[list[str], str, subprocess.Popen | None]] = {}
    stopping = False

    def _shutdown(signum, _frame):
        nonlocal stopping
        stopping = True
        print(f"[render] Sinyal alindi ({signum}), servisler kapatiliyor...", flush=True)
        for _name, (_cmd, _cwd, proc) in workers.items():
            if proc and proc.poll() is None:
                proc.terminate()
        if backend.poll() is None:
            backend.terminate()

    signal.signal(signal.SIGTERM, _shutdown)
    signal.signal(signal.SIGINT, _shutdown)

    if _wait_for_backend(backend):
        print("[render] Backend saglikli (/health/db OK).", flush=True)
    else:
        if backend.poll() is not None:
            print(f"[render] Backend baslatilamadi (cikis kodu: {backend.returncode}).", flush=True)
            raise SystemExit(backend.returncode)
        print("[render] Uyari: /health/db zaman asimina ugradi; arka plan servisleri yine de baslatiliyor.", flush=True)

    if _enabled("ENABLE_AI_WORKER", True):
        groq_key = os.environ.get("GROQ_API_KEY", "").strip()
        if groq_key and groq_key != "GROQ_API_KEY_BURAYA":
            print("[render] AI worker (Groq) baslatiliyor...", flush=True)
            cmd = [sys.executable, "/app/ai/start_worker_container.py"]
            workers["ai_worker"] = (cmd, "/app", subprocess.Popen(cmd, cwd="/app", env=child_env))
        else:
            print("[render] Uyari: GROQ_API_KEY tanimli degil; AI worker baslatilmadi.", flush=True)

    if _enabled("ENABLE_SCRAPER", True):
        print("[render] Scraper baslatiliyor...", flush=True)
        cmd = [sys.executable, "/app/Web_scaper/start_scraper_container.py"]
        workers["scraper"] = (cmd, "/app", subprocess.Popen(cmd, cwd="/app", env=child_env))

    try:
        while not stopping:
            if backend.poll() is not None:
                print(f"[render] Backend durdu (kod: {backend.returncode}). Kapatiliyor.", flush=True)
                _shutdown(signal.SIGTERM, None)
                raise SystemExit(backend.returncode)

            for name, (cmd, cwd, proc) in list(workers.items()):
                if proc is not None and proc.poll() is not None and not stopping:
                    print(f"[render] {name} durdu (kod: {proc.returncode}). 15 sn sonra yeniden baslatilacak.", flush=True)
                    time.sleep(15)
                    if not stopping and backend.poll() is None:
                        workers[name] = (cmd, cwd, subprocess.Popen(cmd, cwd=cwd, env=child_env))

            time.sleep(3)
    finally:
        for _name, (_cmd, _cwd, proc) in workers.items():
            if proc and proc.poll() is None:
                proc.terminate()
        if backend.poll() is None:
            backend.terminate()


if __name__ == "__main__":
    main()
