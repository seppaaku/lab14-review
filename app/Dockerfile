FROM python:3.12-slim
RUN pip install --no-cache-dir psycopg[binary]==3.2.3 \
 && useradd -u 1000 -m app
WORKDIR /app
COPY *.py ./
USER app
EXPOSE 8000
CMD ["python", "-u", "web.py"]
