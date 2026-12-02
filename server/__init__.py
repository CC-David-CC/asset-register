"""Asset Register commands over the existing authenticated Files connection."""
import base64
import re
from uuid import UUID

from webos_storage.policy import Denied, exact
from webos_storage.team_projects import TEAM_CATALOG_FIELDS, TEAM_FIELDS, dispatch_project


def read_native_project(db, names, item, ordinal):
    model, = db.execute('SELECT webos_assets.open_native(%s,%s,%s)', (names, item, ordinal)).fetchone()
    return model


MAX_PROJECT_BYTES = 128 * 1024 * 1024
PROJECT_FIELDS = {
    'project-list': ('after',),
    'project-open': ('project','expectedRevision'),
    'project-save': ('project','title','expectedRevision','data'),
}


def identifier(value):
    if isinstance(value, str):
        try:
            if str(UUID(value)) == value:
                return value
        except ValueError:
            pass
    raise Denied('Expected a WebOS identifier')


def project_receipt(row):
    item,title,revision,digest,size = row[:5]
    return {'id':str(item),'title':title,'acceptedRevision':revision,'sha256':digest,'bytes':size}


def project_request(store, principal, request):
    op = request['operation']
    exact(request, ('resource','operation',*PROJECT_FIELDS[op]))
    if op == 'project-list':
        after = request['after']
        with store.tree(principal) as db:
            rows = db.execute('SELECT * FROM webos_assets.list_projects(%s)',
                              (None if after is None else identifier(after),)).fetchall()
        return {'projects':[project_receipt(row) for row in rows[:64]],'next':str(rows[63][0]) if len(rows)>64 else None}

    project, expected = identifier(request['project']), request['expectedRevision']
    if expected is not None and (not isinstance(expected,str) or
                                 not re.fullmatch(re.escape(project)+r'\.[1-9][0-9]{0,18}',expected)):
        raise Denied('Expected the accepted project revision')
    if op == 'project-open':
        with store.tree(principal) as db:
            row = db.execute('SELECT * FROM webos_assets.open_project(%s,%s)',(project,expected)).fetchone()
        return {**project_receipt(row),'data':base64.b64encode(row[5]).decode('ascii')}

    title, encoded = request['title'], request['data']
    if not isinstance(title,str) or title != title.strip() or not 1 <= len(title) <= 120:
        raise Denied('Expected a Asset Register project name')
    if not isinstance(encoded,str) or not 0 < len(encoded) <= 4*((MAX_PROJECT_BYTES+2)//3):
        raise Denied('Expected a bounded Asset Register project')
    try:
        data = base64.b64decode(encoded,validate=True)
    except ValueError:
        raise Denied('Invalid Asset Register project encoding') from None
    with store.mutation(principal) as db:
        row = db.execute('SELECT * FROM webos_assets.save_project(%s,%s,%s,%s)',(project,title,expected,data)).fetchone()
    return project_receipt(row)


def dispatch(store, principal, request):
    if request.get('resource') != 'asset-register':
        raise Denied('Expected a Asset Register command')
    op = request.get('operation')
    if not isinstance(op, str):
        raise Denied('Expected an Asset Register command')
    if op in PROJECT_FIELDS:
        return project_request(store, principal, request)
    if op in TEAM_FIELDS or op in TEAM_CATALOG_FIELDS:
        return dispatch_project(store, principal, request, app='asset-register', catalog_projects=True)
    raise Denied('Unknown Asset Register command')
