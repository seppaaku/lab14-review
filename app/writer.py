# Writer: inserts one row per second. Reads the password ONCE at start-up,
# re-reads db_host on every reconnect. Logs every committed id.
import time
from common import connect, db_password

PASSWORD = db_password()          # read once: a rotation breaks the writer's next reconnect
conn = None
while True:
    try:
        if conn is None:
            conn = connect(password=PASSWORD)
            conn.execute("CREATE TABLE IF NOT EXISTS notes(id bigserial PRIMARY KEY,"
                         " body text, created_at timestamptz DEFAULT now())")
            print(f"{time.strftime('%H:%M:%S')} connected to {conn.info.host}", flush=True)
        i = conn.execute("INSERT INTO notes(body) VALUES ('order') RETURNING id").fetchone()[0]
        print(f"{time.strftime('%H:%M:%S')} wrote id={i}", flush=True)
    except Exception as e:
        print(f"{time.strftime('%H:%M:%S')} write FAILED: {type(e).__name__}: {str(e).strip()[:80]}", flush=True)
        try: conn and conn.close()
        except Exception: pass
        conn = None
    time.sleep(1)
