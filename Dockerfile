# Aesthelity API for Cloud Run. Build context is the repo root.
FROM python:3.12-slim

ENV PYTHONUNBUFFERED=1 PYTHONDONTWRITEBYTECODE=1
WORKDIR /app

COPY Backend/requirements.txt Backend/requirements.txt
RUN pip install --no-cache-dir -r Backend/requirements.txt

COPY Backend Backend
COPY analysis_engine analysis_engine
# analysis_api.py reads the bundled alias fallback from this exact relative path.
COPY Aesthelity/Aesthelity/Resources/SampleData/ingredient-aliases.json \
     Aesthelity/Aesthelity/Resources/SampleData/ingredient-aliases.json

# Cloud Run supplies PORT; analysis_api.py reads it. Bind all interfaces in the container.
ENV AESTHELITY_API_HOST=0.0.0.0 \
    AESTHELITY_AI_PROVIDER=anthropic \
    AESTHELITY_DEMO_MODE=0

CMD ["python", "Backend/analysis_api.py"]
