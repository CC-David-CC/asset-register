"""Rebuild an editable Asset Register from the authenticated Files connection."""
from webos_storage.policy import Denied
from webos_storage.team_projects import TEAM_FIELDS, dispatch_project


def read_native_project(db, names, item, ordinal):
    result, = db.execute('SELECT webos_assets.open_native(%s,%s,%s)', (names, item, ordinal)).fetchone()
    return result


def dispatch(store, principal, request):
    operation = request.get('operation')
    if not isinstance(operation,str) or operation not in TEAM_FIELDS:
        raise Denied('Unknown Asset Register team command')
    return dispatch_project(store,principal,request,app='asset-register')
