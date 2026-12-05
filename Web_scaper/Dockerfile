FROM python:3.12-slim

WORKDIR /workspace

COPY Web_scaper/requirements.compose.txt /workspace/Web_scaper/requirements.compose.txt
RUN pip install --no-cache-dir -r /workspace/Web_scaper/requirements.compose.txt

COPY contracts /workspace/contracts
COPY Web_scaper /workspace/Web_scaper

CMD ["python", "/workspace/Web_scaper/start_scraper_container.py"]
