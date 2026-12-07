"""Docker icinde Groq API yapilandirmasini dogrulayip AI worker'i baslatir."""
import os
import subprocess
import sys

MODEL = os.environ.get("AI_MODEL", "llama-3.3-70b-versatile")


def main():
    api_key = os.environ.get("GROQ_API_KEY", "").strip()
    if not api_key or api_key == "GROQ_API_KEY_BURAYA":
        print(
            "HATA: GROQ_API_KEY tanimli degil. .env.compose dosyasina gecerli bir "
            "Groq API anahtari ekleyin (https://console.groq.com/keys).",
            flush=True,
        )
        raise SystemExit(1)

    print(f"Groq API hazir (model: {MODEL}). AI worker basliyor.", flush=True)
    raise SystemExit(subprocess.call([sys.executable, "/app/ai/worker.py"]))


if __name__ == "__main__":
    main()
