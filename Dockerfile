<<<<<<< HEAD
FROM python:3.12-slim
=======
FROM python:3.11-slim
>>>>>>> a0fc1d241ea6cb78df8b42c5a2878bc32e67bb7e

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PORT=5000

WORKDIR /app

COPY requirements.txt .
<<<<<<< HEAD
RUN pip install --no-cache-dir -r requirements.txt
=======
RUN pip install --no-cache-dir --upgrade pip \
    && pip install --no-cache-dir -r requirements.txt gunicorn
>>>>>>> a0fc1d241ea6cb78df8b42c5a2878bc32e67bb7e

COPY app.py .
COPY static ./static

EXPOSE 5000

<<<<<<< HEAD
CMD ["sh", "-c", "gunicorn --bind 0.0.0.0:${PORT:-5000} --workers 2 --timeout 120 app:app"]
=======
CMD ["sh", "-c", "gunicorn --bind 0.0.0.0:${PORT} --workers 2 --threads 4 --timeout 120 app:app"]
>>>>>>> a0fc1d241ea6cb78df8b42c5a2878bc32e67bb7e
