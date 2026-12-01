"""Exercise the signed Files contracts on a private database. All fixture writes roll back."""
from contextlib import contextmanager
from copy import deepcopy
from hashlib import sha256
import json
import secrets
import time
from uuid import uuid4

import psycopg


def verify(database, projects, generated=False):
    if not database.startswith('webos_qa_assets_'):
        raise ValueError('A private Asset Register qualification database is required')
    checks = []
    result = {}
    with psycopg.connect(dbname=database) as db:
        sql = db.execute
        epochs = sql('SELECT t.epoch::text,a.epoch::text FROM webos_files.tree_authority t CROSS JOIN webos_files.admission_authority a').fetchone()

        def account(admitted):
            owner, session = 'user:' + str(uuid4()), str(uuid4())
            x, y = secrets.token_urlsafe(32), secrets.token_urlsafe(32)
            sql('INSERT INTO webos_identity.account(subject,username,password_hash,created) VALUES(%s,%s,%s,1)',
                (owner, 'qaassets' + uuid4().hex[:12], 'unusable'))
            sql('INSERT INTO webos_identity.registered_session VALUES(%s,%s,%s,0,%s,%s,%s)',
                (secrets.token_urlsafe(32), session, owner, int(time.time()) + 600, x, y))
            if admitted:
                sql("INSERT INTO webos_files.app_preview VALUES('asset-register',%s)", (owner,))
            return (owner, session, x, y, *epochs)

        @contextmanager
        def actor(identity):
            with db.transaction():
                sql('SET LOCAL ROLE webos_live_files')
                assert sql('SELECT rolsuper,rolbypassrls FROM pg_roles WHERE rolname=current_user').fetchone() == (False, False)
                for key, value in zip(('subject','session','key_x','key_y','tree_epoch','admission_epoch'), identity, strict=True):
                    sql('SELECT set_config(%s,%s,true)', ('webos_files.'+key, value))
                if sql('SELECT webos_files.open_home()').fetchone() == ('pending',):
                    sql("SELECT webos_files.finish_tree_home(ARRAY['Documents'])")
                yield
                sql('RESET ROLE')

        def deny(label, states, operation):
            try:
                with db.transaction():
                    operation()
            except psycopg.Error as error:
                if error.sqlstate not in states:
                    raise
            else:
                raise AssertionError(label)
            checks.append(label)

        def save(path, doc, previous=None):
            data=json.dumps(doc,ensure_ascii=False).encode()
            return sql('SELECT * FROM webos_files.accept_file(%s,%s,%s,%s,%s)', (
                [path], previous[2] if previous else None, data, sha256(data).hexdigest(),
                f'{previous[0]}.{previous[1]}' if previous else None)).fetchone()

        def open_file(path, rev):
            model=json.loads(sql('SELECT webos_assets.open_native(%s,%s,%s)',([path],*rev[:2])).fetchone()[0])
            if generated:
                rendered,=sql('SELECT webos_files.open_generated(%s,%s,%s)',([path],*rev[:2])).fetchone()
                assert rendered is not None and sha256(rendered).hexdigest()==rev[2]
                assert json.loads(rendered)==model
            return model

        manager, worker, ordinary = [account(admitted) for admitted in (True,True,False)]
        filename='Equipment.assetregister'
        routes=deepcopy(projects['Devices - Start'])
        laptop=projects['Laptop - Reference']
        item=routes['assets'][0]
        first,second=routes['sites']
        first['zone']='Asia/Tokyo'
        second['zone']='America/Los_Angeles'
        for asset,site in zip(routes['assets'],routes['sites'],strict=True):
            asset['history'][0]['site']=site
        docfile=laptop['assets'][0]['attachments'][0]
        item['attachments']=[deepcopy(docfile),{**docfile,'id':'second','name':'Retained copy.txt'}]
        routes['assets'][1]['attachments']=[deepcopy(docfile)]
        def event(kind,site,**fields):
            record={'kind':kind,'at':'2027-01-11T15:04:01.123456+09:00','note':'Equipment custody review',
                    'due':'','person':'','condition':'Good',**fields}
            if site is not None:
                record['site']=site
            return record
        item['history'].extend([
            event('assign',first,person='Receiver',due='2027-01-14'),event('loss',first,person='Receiver'),
            event('recover',first),event('transfer',second,from_site=first,location='West dock'),
            event('assign',second,person='Relief worker',due='2028-02-29'),event('return',second,person='Relief worker',condition='Damaged'),
            event('repair',second,condition='Damaged'),event('repaired',second),event('retire',second)])
        projects={**projects,'two-site lifecycle':routes,'empty':{'app':'asset-register','version':1,'assets':[]}}
        copies={}
        timings={}
        for identity,label in ((manager,'manager'),(worker,'worker')):
            with actor(identity):
                current=None
                for key,doc in projects.items():
                    start=time.monotonic()
                    current=save(filename,doc,current)
                    rebuilt=open_file(filename,current)
                    assert rebuilt==doc
                    timings[label+' '+key]=round(time.monotonic()-start,3)
                    if label=='manager': result[key]=rebuilt
                    checks.append(label+' reconstructed '+key)
                copies[label]=current
                deny('Raw attachment rows are private for '+label,['42501'],lambda:sql('TABLE webos_assets.attachment'))
                deny('Raw lifecycle is private for '+label,['42501'],lambda:sql('TABLE webos_assets.event_context'))
                deny('Runtime cannot use unscoped export for '+label,['42501'],lambda:sql('SELECT webos_assets.export_native(1)'))
                if label=='worker':
                    deny('Known foreign file ID with same local filename is denied',['WF409'],lambda:open_file(filename,copies['manager']))
        assert copies['manager'][0] != copies['worker'][0]
        with actor(ordinary):
            deny('Non-enrolled account cannot create an Asset Register file',['42501'],lambda:save(filename,laptop))
        with actor(manager):
            base=copies['manager']
            newer=save(filename,laptop,base)
            assert save(filename,laptop,newer)==newer
            deny('Stale save cannot replace newer repaired register',['WF409'],lambda:save(filename,routes,base))
            assert open_file(filename,newer)==laptop
            bad='Invalid.assetregister'
            def mutate(label,edit,source=routes):
                invalid=deepcopy(source)
                edit(invalid,invalid['assets'][0],invalid['assets'][0]['history'])
                deny(label,['22023'],lambda:save(bad,invalid))
            mutate('Wrong app',lambda d,a,h:d.update(app='records'))
            mutate('Wrong schema',lambda d,a,h:d.update(version=2))
            mutate('Missing assets',lambda d,a,h:d.pop('assets'))
            mutate('Missing attachment list',lambda d,a,h:a.pop('attachments'))
            mutate('Repeated equipment ID',lambda d,a,h:d['assets'].append(deepcopy(a)))
            mutate('Repeated nonempty trimmed serial',lambda d,a,h:d['assets'][1].update(serial=' '+a['serial'].lower()))
            mutate('Repeated serial wrapped in nonbreaking space and tab',lambda d,a,h:d['assets'][1].update(serial='\u00a0'+a['serial'].lower()+'\t'))
            mutate('Transfer location with trailing tab',lambda d,a,h:h[4].update(location='West dock\t'))
            mutate('Whitespace-only repair reason',lambda d,a,h:h[7].update(note='\u00a0'))
            mutate('Invalid calendar zone',lambda d,a,h:d['sites'][0].update(zone='Fixture/Missing'))
            mutate('Duplicate site name',lambda d,a,h:d['sites'][1].update(name=d['sites'][0]['name'].lower()))
            mutate('Unknown destination site',lambda d,a,h:h[4].update(site={**h[4]['site'],'id':'missing'}))
            mutate('Changed embedded site label',lambda d,a,h:h[5].update(site={**h[5]['site'],'name':'Mismatched'}))
            mutate('Wrong transfer origin',lambda d,a,h:h[4].update(from_site=deepcopy(h[4]['site'])))
            mutate('Transfer to current site',lambda d,a,h:h[4].update(site=deepcopy(h[4]['from_site'])))
            mutate('Missing registration',lambda d,a,h:h.pop(0))
            mutate('Duplicate registration',lambda d,a,h:h.insert(1,deepcopy(h[0])))
            mutate('Nonexistent due day',lambda d,a,h:h[5].update(due='2027-02-29'))
            mutate('Invalid timestamp',lambda d,a,h:h[0].update(at='2026-03-32T00:00:00Z'))
            mutate('Empty assignee',lambda d,a,h:h[1].update(person=' '))
            mutate('Return to a different borrower',lambda d,a,h:h[6].update(person='Another borrower'))
            mutate('No reason for repair',lambda d,a,h:h[7].update(note=' '))
            mutate('Retired equipment cannot go on loan',lambda d,a,h:h.append(deepcopy(h[5])))
            mutate('Duplicate attachment ID on same asset',lambda d,a,h:a['attachments'].append(deepcopy(a['attachments'][0])))
            mutate('Wrong attachment byte count',lambda d,a,h:a['attachments'][0].update(size=1))
            mutate('Invalid attachment encoding',lambda d,a,h:a['attachments'][0].update(data='!'))
            mutate('Repair hold refuses a new loan',lambda d,a,h:h.append(deepcopy(h[1])),laptop)
            assert open_file(filename,newer)==laptop
            deny('Failed import leaves no file',['WF404'],lambda:sql('SELECT * FROM webos_files.file_info(%s)',([bad],)))
            recovered=save('Recovered.assetregister',routes)
            assert open_file('Recovered.assetregister',recovered)==routes
        sql("DELETE FROM webos_files.app_preview WHERE app='asset-register' AND subject=%s",(manager[0],))
        with actor(manager):
            deny('Revoked enrollment refuses identical retry',['42501'],lambda:save(filename,laptop,newer))
            deny('Revoked enrollment refuses read',['42501'],lambda:open_file(filename,newer))
        audit=sql("""SELECT count(DISTINCT a.digest),count(*),count(DISTINCT a.asset),count(DISTINCT e.pos)
            FROM webos_assets.attachment a JOIN webos_assets.snapshot k USING(snapshot)
            JOIN webos_assets.event e ON (e.snapshot,e.asset)=(a.snapshot,a.asset)
            WHERE (k.subject,k.item,k.ordinal)=(%s,%s,%s)""",(manager[0],*recovered[:2])).fetchone()
        assert audit==(1,21,2,10)
        checks.extend(['Identical bytes kept under three attachment identities on two assets',
                       'Two account homes retained distinct Files item IDs',
                       'A stale writer can keep its independent recovered copy',
                       'The original stays readable after every rejected import'])
        if generated:
            revisions, generated_count=sql("""SELECT count(*),count(*) FILTER(WHERE r.codec='asset-register/1-json-1'
                AND r.opaque_digest IS NULL) FROM webos_files.revision r
                WHERE (r.subject,r.id)=(%s,%s)""",(manager[0],newer[0])).fetchone()
            assert revisions==generated_count==newer[1]
            checks.append('Signed-in accepts and reopens generated revisions without stored project references')
        db.rollback()
    return {'checks':checks,'seconds':timings,'reconstructed':result}
