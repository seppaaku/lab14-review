import psycopg

PW_FILE = "/run/secrets/app_db_password"
HOST_FILE = "/config/db_host"

def db_host():
    with open(HOST_FILE) as f:
        return f.read().strip()

def db_password():
    with open(PW_FILE) as f:
        return f.read().strip()

def connect(password=None, timeout=1):
    return psycopg.connect(host=db_host(), dbname="app", user="app",
                           password=password or db_password(),
                           connect_timeout=timeout, autocommit=True)
