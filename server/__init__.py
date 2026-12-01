"""Rebuild an editable Asset Register from the authenticated Files connection."""


def read_native_project(db, names, item, ordinal):
    result, = db.execute('SELECT webos_assets.open_native(%s,%s,%s)', (names, item, ordinal)).fetchone()
    return result
