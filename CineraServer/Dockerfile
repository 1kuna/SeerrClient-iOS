FROM python:3.11-slim
RUN apt-get update && apt-get install -y --no-install-recommends ffmpeg \
    && rm -rf /var/lib/apt/lists/*
WORKDIR /app/CineraServer
COPY CineraServer/server.py .
COPY CineraServer/cinera_server ./cinera_server
ENV PYTHONUNBUFFERED=1 PYTHONDONTWRITEBYTECODE=1
EXPOSE 8097
CMD ["python", "server.py"]
