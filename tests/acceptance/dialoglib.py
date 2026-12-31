# Shared by the fake dialog, "expect" and "dlog".
import json, os, re

T = os.environ['ACC_T']


def norm(s):
    # dialog turns a literal \n into a line break; compare words only
    return re.sub(r'\s+', ' ', s.replace('\\n', ' ').replace('\\Z0', '')).strip()


def load():
    try:
        with open(os.path.join(T, 'script')) as f:
            return [json.loads(l) for l in f if l.strip()]
    except FileNotFoundError:
        return []


def read_state():
    try:
        with open(os.path.join(T, 'state')) as f:
            return json.load(f)
    except FileNotFoundError:
        return {'done': [], 'unexpected': []}


def save_state(s):
    with open(os.path.join(T, 'state'), 'w') as f:
        json.dump(s, f)


def log_entries():
    try:
        with open(os.path.join(T, 'dialog.log')) as f:
            return [json.loads(l) for l in f if l.strip()]
    except FileNotFoundError:
        return []
