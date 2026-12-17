from flask import (Flask, render_template, request, redirect, url_for,
                   flash, send_from_directory, session, abort)
from werkzeug.security import generate_password_hash, check_password_hash
import psycopg2
from psycopg2 import errors
import os
import zoneinfo
import subprocess
from datetime import datetime
import hashlib

app = Flask(__name__)
app.secret_key = os.environ.get('SECRET_KEY', 'dev-key-change-me')
# Кука сесії не передається зі сторонніх сайтів (додатковий захист від CSRF)
app.config.update(SESSION_COOKIE_SAMESITE='Lax', SESSION_COOKIE_HTTPONLY=True)

BACKUP_DIR = os.environ.get('BACKUP_DIR', '/backups')
SCRIPTS_DIR = '/scripts'
LOG_FILE = os.path.join(BACKUP_DIR, 'backup.log')
ACTIONS_LOG = os.path.join(BACKUP_DIR, 'actions.log')
KYIV_TZ = zoneinfo.ZoneInfo("Europe/Kyiv")


# ---------- Допоміжні функції ----------

def format_size(size_bytes):
    if size_bytes < 1024:
        return f"{size_bytes} B"
    elif size_bytes < 1024 * 1024:
        return f"{size_bytes / 1024:.2f} KB"
    else:
        return f"{size_bytes / (1024 * 1024):.2f} MB"


def is_safe_name(name):
    """Ім'я має бути без шляху і мати розширення файлу копії."""
    return name == os.path.basename(name) and name.endswith(('.sql.gz', '.sql.gz.gpg'))


def short_error(e):
    msg = (getattr(e, 'stderr', None) or str(e) or '').strip()
    return msg[-300:] if len(msg) > 300 else msg


def log_action(action, filename=''):
    ts = datetime.now(KYIV_TZ).strftime('%Y-%m-%d %H:%M:%S')
    user = session.get('username', '?')
    try:
        with open(ACTIONS_LOG, 'a', encoding='utf-8') as f:
            f.write(f"{ts}|{user}|{action}|{filename}\n")
    except OSError:
        pass


def read_actions():
    rows = []
    try:
        with open(ACTIONS_LOG, encoding='utf-8') as f:
            for line in f:
                parts = line.rstrip('\n').split('|')
                if len(parts) == 4:
                    rows.append(parts)
    except FileNotFoundError:
        pass
    return rows


def latest_backup_name():
    if not os.path.isdir(BACKUP_DIR):
        return ''
    files = [f for f in os.listdir(BACKUP_DIR) if f.endswith('.sql.gz.gpg')]
    if not files:
        return ''
    return max(files, key=lambda f: os.path.getmtime(os.path.join(BACKUP_DIR, f)))


def get_conn():
    return psycopg2.connect(
        host=os.environ.get('PGHOST', 'postgres'),
        user=os.environ.get('PGUSER'),
        password=os.environ.get('PGPASSWORD'),
        dbname=os.environ.get('PGDATABASE'),
    )


def init_users_table():
    conn = get_conn()
    try:
        with conn, conn.cursor() as cur:
            cur.execute("""
                CREATE TABLE IF NOT EXISTS users (
                    id SERIAL PRIMARY KEY,
                    username VARCHAR(50) UNIQUE NOT NULL,
                    password_hash TEXT NOT NULL,
                    created_at TIMESTAMP DEFAULT NOW()
                )
            """)
    finally:
        conn.close()


# ---------- Автентифікація ----------

@app.before_request
def require_login():
    if request.endpoint in ('login', 'register', 'static'):
        return None
    if not session.get('user_id'):
        return redirect(url_for('login'))


@app.route('/register', methods=['GET', 'POST'])
def register():
    if request.method == 'POST':
        username = request.form.get('username', '').strip()
        password = request.form.get('password', '')
        confirm = request.form.get('confirm', '')
        if len(username) < 3 or len(username) > 50:
            flash('Логін має містити від 3 до 50 символів', 'danger')
        elif len(password) < 6:
            flash('Пароль має містити щонайменше 6 символів', 'danger')
        elif password != confirm:
            flash('Паролі не збігаються', 'danger')
        else:
            try:
                init_users_table()
                conn = get_conn()
                try:
                    with conn, conn.cursor() as cur:
                        cur.execute(
                            "INSERT INTO users (username, password_hash) VALUES (%s, %s)",
                            (username, generate_password_hash(password)))
                finally:
                    conn.close()
                flash('Реєстрація успішна! Тепер увійдіть.', 'success')
                return redirect(url_for('login'))
            except errors.UniqueViolation:
                flash('Користувач з таким іменем уже існує', 'danger')
            except psycopg2.Error:
                flash('Помилка бази даних, спробуйте пізніше', 'danger')
    return render_template('register.html')


@app.route('/login', methods=['GET', 'POST'])
def login():
    if request.method == 'POST':
        username = request.form.get('username', '').strip()
        password = request.form.get('password', '')
        try:
            init_users_table()
            conn = get_conn()
            try:
                with conn, conn.cursor() as cur:
                    cur.execute("SELECT id, password_hash FROM users WHERE username = %s", (username,))
                    row = cur.fetchone()
            finally:
                conn.close()
        except psycopg2.Error:
            flash('Помилка бази даних, спробуйте пізніше', 'danger')
            return render_template('login.html')
        if row and check_password_hash(row[1], password):
            session.clear()
            session['user_id'] = row[0]
            session['username'] = username
            return redirect(url_for('index'))
        flash('Невірний логін або пароль', 'danger')
    return render_template('login.html')


@app.route('/logout', methods=['POST'])
def logout():
    session.clear()
    return redirect(url_for('login'))


# ---------- Головна сторінка ----------

@app.route('/')
def index():
    backups = []
    total_size_bytes = 0

    # Хто створив кожну копію (з журналу дій); решта створені cron
    owners = {r[3]: r[1] for r in read_actions() if r[2] == 'create'}

    if os.path.exists(BACKUP_DIR):
        for f in os.listdir(BACKUP_DIR):
            if f.endswith(('.sql.gz', '.sql.gz.gpg')):
                path = os.path.join(BACKUP_DIR, f)
                size = os.path.getsize(path)
                total_size_bytes += size
                mtime = datetime.fromtimestamp(os.path.getmtime(path), tz=KYIV_TZ).strftime('%Y-%m-%d %H:%M:%S')
                backups.append({
                    'name': f,
                    'size': f"{size / 1024:.2f} KB",
                    'date': mtime,
                    'is_encrypted': f.endswith('.gpg'),
                    'owner': owners.get(f, 'cron (автоматично)'),
                })

    # Сортуємо за датою (новіші зверху)
    backups.sort(key=lambda x: x['date'], reverse=True)

    stats = {
        'count': len(backups),
        'total_size': format_size(total_size_bytes),
        'last_backup': backups[0]['date'] if backups else "Немає",
    }
    return render_template('index.html', backups=backups, stats=stats)


# ---------- Дії з копіями ----------

@app.route('/create', methods=['POST'])
def create_backup():
    try:
        subprocess.run([os.path.join(SCRIPTS_DIR, 'backup.sh')],
                       check=True, capture_output=True, text=True, timeout=600)
        flash('Бекап успішно створено!', 'success')
        log_action('create', latest_backup_name())
    except subprocess.TimeoutExpired:
        flash('Створення бекапу триває надто довго. Перегляньте логи.', 'danger')
    except subprocess.CalledProcessError as e:
        flash(f'Бекап не створено або не пройшов перевірку. Дивіться логи. {short_error(e)}', 'danger')
    return redirect(url_for('index'))


@app.route('/restore/<filename>', methods=['POST'])
def restore_backup(filename):
    if not is_safe_name(filename):
        flash('Некоректне ім\'я файлу', 'danger')
        return redirect(url_for('index'))
    try:
        subprocess.run([os.path.join(SCRIPTS_DIR, 'restore.sh'), os.path.join(BACKUP_DIR, filename)],
                       check=True, capture_output=True, text=True, timeout=600)
        flash(f'Базу успішно відновлено з {filename}', 'success')
        log_action('restore', filename)
    except subprocess.TimeoutExpired:
        flash('Відновлення триває надто довго. Перегляньте логи.', 'danger')
    except subprocess.CalledProcessError as e:
        flash(f'Помилка при відновленні: {short_error(e)}', 'danger')
    return redirect(url_for('index'))


@app.route('/delete/<filename>', methods=['POST'])
def delete_backup(filename):
    if not is_safe_name(filename):
        flash('Некоректне ім\'я файлу', 'danger')
        return redirect(url_for('index'))
    try:
        file_path = os.path.join(BACKUP_DIR, filename)
        if os.path.exists(file_path):
            os.remove(file_path)
            sha_path = file_path + '.sha256'
            if os.path.exists(sha_path):
                os.remove(sha_path)
            flash(f'Файл {filename} успішно видалено', 'success')
            log_action('delete', filename)
        else:
            flash('Файл не знайдено', 'danger')
    except Exception as e:
        flash(f'Помилка при видаленні: {e}', 'danger')
    return redirect(url_for('index'))


@app.route('/download/<filename>')
def download_backup(filename):
    if not is_safe_name(filename):
        abort(404)
    return send_from_directory(BACKUP_DIR, filename, as_attachment=True)


@app.route('/verify/<filename>', methods=['POST'])
def verify_backup(filename):
    if not is_safe_name(filename):
        flash('Некоректне ім\'я файлу', 'danger')
        return redirect(url_for('index'))
    file_path = os.path.join(BACKUP_DIR, filename)
    sum_path = file_path + '.sha256'
    if not os.path.exists(file_path):
        flash('Файл не знайдено', 'danger')
    elif not os.path.exists(sum_path):
        flash('Для цього файлу немає контрольної суми (.sha256)', 'danger')
    else:
        h = hashlib.sha256()
        with open(file_path, 'rb') as f:
            for chunk in iter(lambda: f.read(8192), b''):
                h.update(chunk)
        with open(sum_path) as f:
            expected = f.read().split()[0]
        if h.hexdigest() == expected:
            flash(f'Цілісність підтверджено: {filename}', 'success')
        else:
            flash(f'УВАГА: файл {filename} пошкоджено або змінено!', 'danger')
    return redirect(url_for('index'))


# ---------- Логи та історія ----------

@app.route('/logs')
def view_logs():
    logs = "Лог-файл порожній або не знайдений."
    if os.path.exists(LOG_FILE):
        with open(LOG_FILE, 'r', encoding='utf-8') as f:
            logs = f.read()
    return render_template('logs.html', logs=logs)


@app.route('/history')
def history():
    me = session.get('username')
    rows = [r for r in read_actions() if r[1] == me]
    return render_template('history.html', rows=list(reversed(rows)))


if __name__ == '__main__':
    app.run(host='0.0.0.0', port=5000)