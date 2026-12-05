"""Asset Register commands over the existing authenticated Files connection."""
import base64
import json
import re
from datetime import date
from uuid import UUID

from webos_storage.policy import Denied, exact, integer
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
SERVICE_FIELDS = {
    'service-list': ('manager',),
    'service-options': ('project','revision'),
    'service-start': ('plan','business','project','revision','equipment','due'),
    'service-open': ('plan',),
    'service-visit-choices': ('plan',),
    'service-assign': ('plan','visit','scope'),
    'service-submit': ('plan','visit','requestId','revision','work','parts','deferred','resolved','nextDue'),
}
WARRANTY_FIELDS = {
    'warranty-list': ('lane',),
    'warranty-install-options': ('business','project','revision'),
    'warranty-install': ('record','business','project','revision','equipment','visit','expires','terms','supplier','customer','currency'),
    'warranty-callback-choices': ('installation',),
    'warranty-open-case': ('installation','visit','estimate','issue'),
    'warranty-open': ('case',),
    'warranty-diagnose': ('case','requestId','revision','fault','repair'),
    'warranty-supplier-reply': ('case','requestId','covered','statement'),
    'warranty-review': ('case','requestId','coverage','customerDue','reason'),
    'warranty-invoice-options': ('case','project','revision'),
    'warranty-make-invoice': ('case','project','revision','client'),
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


def field_text(value, limit):
    if not isinstance(value, str) or len(value)>limit or not value.strip() or '\x00' in value:
        raise Denied('Expected a service description')
    return value.strip()


def calendar_day(value):
    if not isinstance(value, str) or not re.fullmatch(r'[0-9]{4}-[0-9]{2}-[0-9]{2}',value):
        raise Denied('Choose a calendar day')
    try:
        return date.fromisoformat(value)
    except ValueError:
        raise Denied('Choose a calendar day') from None


def accepted_revision(value):
    if not isinstance(value, str) or not re.fullmatch(r'[0-9a-f-]{36}\.[1-9][0-9]{0,18}',value):
        raise Denied('Expected an accepted revision')
    identifier(value.split('.')[0])
    return value


def service_parts(items):
    if not isinstance(items, list) or len(items)>50:
        raise Denied('Expected the parts used on this visit')
    output = []
    for part in items:
        if not isinstance(part, dict):
            raise Denied('Expected a part, quantity and unit')
        exact(part, ('name','quantity','unit'))
        qty = part['quantity']
        if type(qty) not in (int, float) or not 0<qty<=100000:
            raise Denied('Enter a positive part quantity')
        output.append({'name':field_text(part['name'],120),'quantity':qty,'unit':field_text(part['unit'],30)})
    return json.dumps(output,ensure_ascii=False)


def service_request(store, principal, request):
    op = request['operation']
    exact(request, ('resource','operation',*SERVICE_FIELDS[op]))
    args = (identifier(request['plan']),) if 'plan' in request else ()
    if op == 'service-list':
        if type(request['manager']) is not bool:
            raise Denied('Choose a service view')
        args = (request['manager'],)
    elif op in ('service-options','service-start'):
        project = identifier(request['project'])
        expected = accepted_revision(request['revision'])
        if not expected.startswith(project+'.'):
            raise Denied('Choose the accepted register revision')
        if op == 'service-options':
            args = (project,expected)
        else:
            equipment = request['equipment']
            if not isinstance(equipment,str) or not equipment.strip() or '\x00' in equipment:
                raise Denied('Choose equipment from the register')
            args += (identifier(request['business']),project,expected,equipment,calendar_day(request['due']))
    elif op == 'service-assign':
        args += (identifier(request['visit']),field_text(request['scope'],200))
    elif op == 'service-submit':
        deferred, resolved = request['deferred'], request['resolved']
        if not isinstance(deferred,list) or len(deferred)>30 or not isinstance(resolved,list) or len(resolved)>50:
            raise Denied('Expected carried and resolved defects')
        args += (identifier(request['visit']),identifier(request['requestId']),accepted_revision(request['revision']),
                 field_text(request['work'],4000),service_parts(request['parts']),[field_text(item,400) for item in deferred],
                 [UUID(identifier(item)) for item in resolved],calendar_day(request['nextDue']))
    function = op.replace('-', '_')
    parameters = ','.join(['%s']*len(args))
    access = store.tree if op in ('service-list','service-options','service-open','service-visit-choices') else store.mutation
    with access(principal) as db:
        return db.execute(f'SELECT webos_assets.{function}({parameters})',args).fetchone()[0]


def warranty_request(store, principal, request):
    op = request['operation']
    exact(request, ('resource','operation',*WARRANTY_FIELDS[op]))
    args = (identifier(request['case']),) if 'case' in request else ()
    if op == 'warranty-list':
        lane = request['lane']
        if lane not in ('assets','field','billing'):
            raise Denied('Choose a warranty view')
        args = (lane,)
    elif op in ('warranty-install-options','warranty-install','warranty-invoice-options','warranty-make-invoice'):
        project, revision = identifier(request['project']), accepted_revision(request['revision'])
        if not revision.startswith(project+'.'):
            raise Denied('Choose the accepted project revision')
        args += (project,revision)
        if op.startswith('warranty-install'):
            args = (identifier(request['business']),*args)
        if op == 'warranty-install':
            accounts = [request['supplier'],request['customer']]
            for account in accounts:
                if not isinstance(account,str) or not account.startswith('user:'):
                    raise Denied('Choose the supplier and customer accounts')
                identifier(account[5:])
            currency = request['currency']
            if not isinstance(currency,str) or not re.fullmatch('[A-Z]{3}',currency):
                raise Denied('Choose the warranty currency')
            equipment = request['equipment']
            if not isinstance(equipment,str) or not equipment.strip() or '\x00' in equipment:
                raise Denied('Choose registered equipment')
            args = (identifier(request['record']),*args,equipment,identifier(request['visit']),
                    calendar_day(request['expires']),field_text(request['terms'],2000),*accounts,currency)
        elif op == 'warranty-make-invoice':
            args += (field_text(request['client'],128),)
    elif op in ('warranty-callback-choices','warranty-open-case'):
        args = (identifier(request['installation']),)
        if op == 'warranty-open-case':
            args += (identifier(request['visit']),integer(request['estimate'],1,9007199254740991),field_text(request['issue'],2000))
    elif op == 'warranty-diagnose':
        args += (identifier(request['requestId']),accepted_revision(request['revision']),
                 field_text(request['fault'],2000),field_text(request['repair'],4000))
    elif op == 'warranty-supplier-reply':
        args += (identifier(request['requestId']),integer(request['covered'],0,9007199254740991),field_text(request['statement'],2000))
    elif op == 'warranty-review':
        coverage = request['coverage']
        if coverage not in ('full','partial','declined'):
            raise Denied('Choose a warranty coverage decision')
        args += (identifier(request['requestId']),coverage,integer(request['customerDue'],0,9007199254740991),
                 field_text(request['reason'],2000))
    function = op.replace('-', '_')
    parameters = ','.join(['%s']*len(args))
    reads = ('warranty-list','warranty-install-options','warranty-callback-choices','warranty-open','warranty-invoice-options')
    access = store.tree if op in reads else store.mutation
    with access(principal) as db:
        return db.execute(f'SELECT webos_assets.{function}({parameters})',args).fetchone()[0]


def dispatch(store, principal, request):
    if request.get('resource') != 'asset-register':
        raise Denied('Expected a Asset Register command')
    op = request.get('operation')
    if not isinstance(op, str):
        raise Denied('Expected an Asset Register command')
    if op in PROJECT_FIELDS:
        return project_request(store, principal, request)
    if op in SERVICE_FIELDS:
        return service_request(store, principal, request)
    if op in WARRANTY_FIELDS:
        return warranty_request(store, principal, request)
    if op in TEAM_FIELDS or op in TEAM_CATALOG_FIELDS:
        return dispatch_project(store, principal, request, app='asset-register', catalog_projects=True)
    raise Denied('Unknown Asset Register command')
