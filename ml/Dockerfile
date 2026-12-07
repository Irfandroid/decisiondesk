FROM python:3.12-slim

WORKDIR /app
ENV PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1

COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

COPY ml ./ml
COPY db ./db

RUN python ml/train.py && python -m unittest discover -s ml/tests -v && python ml/export_sql.py

CMD ["python", "-c", "print('model artifact ready: /app/ml/models/model.json')"]
