"""Exercise Asset Register working copies and authenticated contributions with the production Files role."""
from base64 import b64encode, b64decode
from contextlib import contextmanager
from copy import deepcopy
from hashlib import sha256
import json
import secrets
import time
from uuid import uuid4

import psycopg


def verify(database,clean,generated=False,catalog=False,*,retirement=False,migration=None,devices=None):
    if retirement:
        expected_database,expected_count = (
            ('webos_qa_retired_wiki_package01',224) if migration else ('webos_qa_retired_asset_package01',225)
        )
        if database != expected_database or devices is None:
            raise ValueError('Use the isolated retirement restore and the Devices fixture')
    elif not database.startswith(('webos_qa_asset_','webos_qa_assets_')):
        raise ValueError('Disposable Asset Register database required')
    results=[]
    items={}
    current_subject=None
    with psycopg.connect(dbname=database) as db:
        sql=db.execute
        if retirement:
            assert sql('SELECT count(*) FROM webos_release.migration').fetchone() == (expected_count,)
            if migration:
                sql('SET LOCAL ROLE webos_live_migrator')
                sql(migration)
                sql('RESET ROLE')
        epochs=sql('SELECT t.epoch::text,a.epoch::text FROM webos_files.tree_authority t CROSS JOIN webos_files.admission_authority a').fetchone()

        def account():
            who='user:'+str(uuid4())
            sid=str(uuid4())
            x,y=secrets.token_urlsafe(32),secrets.token_urlsafe(32)
            sql('INSERT INTO webos_identity.account(subject,username,password_hash,created) VALUES(%s,%s,%s,1)',
                (who,'qaasset'+uuid4().hex[:12],'unusable'))
            sql('INSERT INTO webos_identity.registered_session VALUES(%s,%s,%s,0,%s,%s,%s)',
                (secrets.token_urlsafe(32),sid,who,int(time.time())+600,x,y))
            sql('INSERT INTO webos_teams.enrolled VALUES(%s)',(who,))
            sql("INSERT INTO webos_files.app_preview VALUES('asset-register',%s)",(who,))
            return (who,sid,x,y,*epochs)

        @contextmanager
        def session(creds,ready=True):
            nonlocal current_subject
            current_subject=creds[0]
            with db.transaction():
                sql('SET LOCAL ROLE webos_live_files')
                assert sql('SELECT rolsuper,rolbypassrls FROM pg_roles WHERE rolname=current_user').fetchone()==(False,False)
                for k,v in zip(('subject','session','key_x','key_y','tree_epoch','admission_epoch'),creds,strict=True):
                    sql('SELECT set_config(%s,%s,true)',('webos_files.'+k,v))
                if ready and sql('SELECT webos_files.open_home()').fetchone()==('pending',):
                    sql("SELECT webos_files.finish_tree_home(ARRAY['Documents'])")
                yield
                sql('RESET ROLE')

        def one(stmt,*args):
            return sql(stmt,args).fetchone()[0]

        def deny(label,code,operation):
            try:
                with db.transaction():
                    operation()
            except psycopg.Error as err:
                if err.sqlstate!=code:
                    raise
            else:
                raise AssertionError(label)
            results.append(label)

        def info(name):
            if catalog:
                return catalog_record(sql('SELECT * FROM webos_assets.open_project(%s,NULL)',
                                          (items[current_subject,name],)).fetchone())
            return sql('SELECT * FROM webos_files.file_info(%s)',([name],)).fetchone()

        def catalog_record(row):
            return row[0],int(row[2].split('.')[1]),row[3],row[4]

        def token(rev):
            return f'{rev[0]}.{rev[1]}'

        def save(name,doc,prev=None):
            b=doc if isinstance(doc,bytes) else json.dumps(doc,ensure_ascii=False).encode()
            if catalog:
                item=prev[0] if prev else uuid4()
                row=sql('SELECT * FROM webos_assets.save_project(%s,%s,%s,%s)',
                        (item,name,token(prev) if prev else None,b)).fetchone()
                items[current_subject,name]=item
                return catalog_record(row)
            return sql("SELECT * FROM webos_files.accept_file(%s,%s,%s,%s,%s)",
                ([name],prev[2] if prev else None,b,sha256(b).hexdigest(),token(prev) if prev else None)).fetchone()

        def share(name,permission,rev):
            if catalog:
                return one("SELECT webos_teams.share_app_document('asset-register',%s,%s,%s,%s,%s)",
                           team,rev[0],token(rev),worker[0],permission)
            return one("SELECT webos_teams.share_document('asset-register',%s,%s,%s,%s,%s)",team,[name],token(rev),worker[0],permission)

        def take(target,name,key):
            if catalog:
                item=one("SELECT webos_teams.take_app_document('asset-register',%s,%s,%s,%s)",team,target,name,key)
                items[current_subject,name]=item
                return item
            return one("SELECT webos_teams.take_document('asset-register',%s,%s,%s,%s)",team,target,name,key)

        def submit(target,name,rev,base):
            if catalog:
                return one("SELECT webos_teams.submit_app_document('asset-register',%s,%s,%s,%s,%s)",
                           team,target,rev[0],token(rev),token(base))
            return one("SELECT webos_teams.submit_document('asset-register',%s,%s,%s,%s,%s)",team,target,[name],token(rev),token(base))

        def projects():
            if catalog:
                return sql("SELECT name,permission FROM webos_teams.document_sources('asset-register') WHERE catalog").fetchall()
            return sql("SELECT name,permission FROM webos_teams.documents('asset-register')").fetchall()

        def read(name,rev):
            if catalog:
                return json.loads(sql('SELECT * FROM webos_assets.open_project(%s,%s)',(rev[0],token(rev))).fetchone()[5])
            return json.loads(one('SELECT webos_assets.open_native(%s,%s,%s)',[name],*rev[:2]))

        manager,worker,other=account(),account(),account()
        team=uuid4()
        name='Facilities register.assetregister'
        local='Facilities working copy.assetregister'
        another='Independent register.assetregister'
        def append(doc,kind,note,person=''):
            revised=deepcopy(doc)
            revised['assets'][0]['history'].append(dict(kind=kind,at='2027-01-14T13:00:00Z',
                condition='Good',note=note,person=person,due=''))
            return revised
        repaired=append(clean,'repaired','Replacement hinge passed inspection')
        assigned=append(repaired,'assign','Equipment collected','Mika Lane')
        with session(manager):
            one('SELECT webos_teams.create_business(%s,%s)',team,'Facilities rehearsal')
            home=save(name,clean)
            if catalog:
                assert [catalog_record(row) for row in sql('SELECT * FROM webos_assets.list_projects(NULL)')]==[home]
                deny('The catalog rejects a different application document','22023',lambda:save(name,{**clean,'app':'hiring'},home))
            deny('Sharing requires current business membership','42501',lambda:share(name,'read',home))
            one('SELECT webos_teams.set_worker(%s,%s,true)',team,worker[0])
            target=share(name,'read',home)
        with session(other):
            second_team=uuid4()
            one('SELECT webos_teams.create_business(%s,%s)',second_team,'Independent facilities business')
            collision=save(name,clean)
            assert read(name,collision)==clean and collision[0]!=home[0]
            assert projects()==[]
            deny('Same serial and project ID at another business grant no access','42501',lambda:take(target,local,uuid4()))
        with session(worker):
            assert projects()==[(name,'read')]
            if catalog:
                deny('A working-copy grant cannot open a known owner project directly','WF404',lambda:read(name,home))
            deny('Raw team editions are private','42501',lambda:sql('TABLE webos_assets.team_edition'))
            deny('Raw custody facts are private','42501',lambda:sql('SELECT * FROM webos_assets.custody_facts(1)'))
            key=uuid4()
            item=take(target,local,key)
            assert take(target,local,key)==item
            base=info(local)
            assert base[2]==home[2] and read(local,base)==clean
            edit=save(local,repaired,base)
            deny('Reader can save a private repair but cannot contribute it','42501',lambda:submit(target,local,edit,home))
        with session(manager):
            assert token(info(name))==token(home) and read(name,home)==clean
            assert share(name,'edit',home)==target
        with session(worker):
            imported=save(another,repaired)
            deny('Independent import with matching ID cannot be submitted','42501',lambda:submit(target,another,imported,home))
            rev=edit
            def rewrite_holder(a):
                a['history'][1]['person']='Other borrower'
                a['history'][2]['person']='Other borrower'
            def rewrite_site(doc,a):
                site={'id':'dock','name':'Dock','zone':'Europe/London'}
                doc['sites']=[site]
                for event in a['history']:event['site']=site
            def corrupt_bytes(a):
                a['attachments'][0].update(data='YQ==',size=1)
            for label,change in [
                    ('Historical note',lambda d,a:a['history'][2].update(note='Erased damage')),
                    ('Historical holder',lambda d,a:rewrite_holder(a)),
                    ('Retroactive site',rewrite_site),
                    ('Historical attachment bytes',lambda d,a:corrupt_bytes(a)),
                    ('Historical attachment removal',lambda d,a:a['attachments'].clear()),
                    ('Removal of registered asset',lambda d,a:d['assets'].clear())]:
                altered=deepcopy(repaired)
                change(altered,altered['assets'][0])
                rev=save(local,altered,rev)
                deny(label+' cannot replace recorded custody','42501',lambda:submit(target,local,rev,home))
                assert read(local,rev)==altered
            edit=save(local,repaired,rev)
            accepted=submit(target,local,edit,home)
            assert submit(target,local,edit,home)==accepted
            old='Pending change.assetregister'
            take(target,old,uuid4())
            pending=save(old,append(repaired,'loss','Pending search after inventory'),info(old))
        with session(manager):
            latest=info(name)
            assert token(latest)==accepted and latest[1]==2 and read(name,latest)==repaired
            owner_edit=save(name,assigned,latest)
            if catalog:
                deny('A stale owner save cannot undo accepted custody','WF409',lambda:save(name,repaired,latest))
        with session(worker):
            deny('Manager reassignment wins over an old working copy','WF409',lambda:submit(target,old,pending,latest))
            assert read(old,pending)['assets'][0]['history'][-1]['kind']=='loss'
            current='Current custody.assetregister'
            take(target,current,uuid4())
            current_rev=info(current)
            assert read(current,current_rev)==assigned
            if catalog:
                returned=append(assigned,'return','Returned to facilities','Mika Lane')
                returned_copy=save(current,returned,current_rev)
                new_accepted=submit(target,current,returned_copy,owner_edit)
                assert new_accepted==f'{home[0]}.4' and submit(target,current,returned_copy,owner_edit)==new_accepted
        with session(manager):
            if catalog:
                owner_edit=info(name)
                assert token(owner_edit)==new_accepted and read(name,owner_edit)==returned
                results.append('A worker return clears the current checkout and retains all earlier custody facts')
            assert share(name,'none',owner_edit)==target
        with session(worker):
            assert projects()==[] and read(local,edit)==repaired
            assert read(current,returned_copy if catalog else current_rev)==(returned if catalog else assigned)
            deny('Withdrawing edit denies prior submission receipt replay','42501',lambda:submit(target,local,edit,home))
            deny('Withdrawing read denies repeated working copy request','42501',lambda:take(target,local,key))
        with session(manager):
            share(name,'edit',owner_edit)
            one('SELECT webos_teams.set_worker(%s,%s,false)',team,worker[0])
        with session(worker):
            deny('Membership removal cancels access even with the project ID','42501',lambda:take(target,local,key))
        with session(manager):
            one('SELECT webos_teams.set_worker(%s,%s,true)',team,worker[0])
        with session(worker):
            assert projects()==[]
            deny('Rejoining requires a new project grant','42501',lambda:take(target,current,uuid4()))
        with session(other):
            assert token(info(name))==token(collision)
        events=sql('SELECT ordinal,actor FROM webos_files.revision WHERE (subject,id)=(%s,%s) ORDER BY ordinal',(manager[0],home[0])).fetchall()
        assert events==[(1,manager[0]),(2,worker[0]),(3,manager[0])]+([(4,worker[0])] if catalog else [])
        results.extend(['The actor for the accepted repair is the authenticated worker',
                        'The later holder is recorded separately from the manager who assigned it',
                        'Duplicate delivery produces one accepted revision',
                        'Both saved versions survive the conflict',
                        'Delivered copies reopen after the grant ends',
                        'The unrelated business retains its original LAP-07 register'])
        if generated:
            assert one("""SELECT count(*) FROM webos_files.revision WHERE (subject,id)=(%s,%s)
                AND codec='asset-register/1-json-1' AND opaque_digest IS NULL""",manager[0],home[0])==(4 if catalog else 3)
        if catalog:
            assert one('''SELECT count(*) FROM webos_files.revision r WHERE (r.subject,r.id)=(%s,%s)
                AND NOT EXISTS(SELECT FROM webos_files.location l WHERE (l.subject,l.id)=(r.subject,r.id))
                AND NOT EXISTS(SELECT FROM webos_files.content b WHERE b.digest=r.digest)''',manager[0],home[0])==4
            results.append('All four catalog revisions regenerate from custody rows without whole-project blobs')
        if generated and not catalog:
            earlier='Earlier facilities register.assetregister'
            good='Earlier accepted repair.assetregister'
            bad='Earlier altered history.assetregister'
            source_bytes=json.dumps(clean,ensure_ascii=False,indent=2).encode()
            proposal_bytes=json.dumps(repaired,ensure_ascii=False,indent=2).encode()
            sql("DELETE FROM webos_files.project_extension WHERE extension='.assetregister'")
            with session(manager):
                earlier_base=save(earlier,source_bytes)
                earlier_project=share(earlier,'edit',earlier_base)
            with session(worker):
                take(earlier_project,good,uuid4())
                earlier_repair=save(good,proposal_bytes,info(good))
                take(earlier_project,bad,uuid4())
                changed=deepcopy(repaired)
                changed['assets'][0]['history'][2]['note']='Rewritten custody record'
                earlier_bad=save(bad,changed,info(bad))
            sql("INSERT INTO webos_files.project_extension VALUES('.assetregister','asset-register/1-json-1')")
            with session(worker):
                deny('An older proposal cannot rewrite custody during conversion','42501',
                    lambda:submit(earlier_project,bad,earlier_bad,earlier_base))
                accepted=submit(earlier_project,good,earlier_repair,earlier_base)
                assert accepted==f'{earlier_base[0]}.2'
                assert submit(earlier_project,good,earlier_repair,earlier_base)==accepted
            with session(manager):
                latest=info(earlier)
                assert token(latest)==accepted and read(earlier,latest)==repaired
            assert sql("""SELECT codec,opaque_digest,actor FROM webos_files.revision
                WHERE (subject,id,ordinal)=(%s,%s,2)""",(manager[0],earlier_base[0])).fetchone()==(
                    'asset-register/1-json-1',None,worker[0])
            for who,revision,body in ((manager[0],earlier_base,source_bytes),(worker[0],earlier_repair,proposal_bytes)):
                assert one('SELECT webos_files.revision_bytes(%s,%s,%s)',who,*revision[:2])==body
            results.append('One new generated manager revision retains the original actor and both earlier wire forms')
        if retirement:
            def with_private_attachment(doc):
                private=deepcopy(doc)
                data=('Private receipt '+uuid4().hex).encode()
                private['assets'][0]['attachments'].append({
                    'id':str(uuid4()),'name':'Private receipt.txt','type':'text/plain',
                    'size':len(data),'data':b64encode(data).decode(),
                })
                return private,sha256(data).hexdigest()

            def purge():
                with db.transaction():
                    sql('SET LOCAL ROLE webos_live_renewal')
                    assert sql('SELECT rolsuper,rolbypassrls FROM pg_roles WHERE rolname=current_user').fetchone()==(False,False)
                    stats=one('SELECT webos_credit.purge_retired_files(%s)',manager[0])
                    sql('RESET ROLE')
                    return stats

            retiring='Retiring facilities register.assetregister'
            private_doc,private_digest=with_private_attachment(devices)
            old_draft,draft_digest=with_private_attachment(clean)
            with session(manager):
                pending_draft=save(retiring,old_draft)
                offered=save(retiring,clean,pending_draft)
                surviving=share(retiring,'edit',offered)
                personal=save('Private site equipment.assetregister',private_doc)
                private_doc['assets'][0]['name']='Reconciled private inventory'
                updated_personal=save('Private site equipment.assetregister',private_doc,personal)
                assert updated_personal[1]==2
                deny('Files cannot invoke the private custody deleter','42501',
                     lambda:one('SELECT webos_assets.purge_private_project(%s,%s)',manager[0],personal[0]))
            new_copy='New custody contribution.assetregister'
            with session(worker):
                take(surviving,new_copy,uuid4())
                proposal=save(new_copy,repaired,info(new_copy))
                submitted=submit(surviving,new_copy,proposal,offered)
                assert submitted==f'{offered[0]}.3' and submit(surviving,new_copy,proposal,offered)==submitted
            deny('Renewal cannot purge the active manager’s equipment','42501',purge)

            # Retire after the earlier project was closed. Keep its receipts
            # independently of the original team binding and owner listing.
            owner_list='app_project' if catalog else 'location'
            sql(f'DELETE FROM webos_files.{owner_list} WHERE (subject,id)=(%s,%s)',(manager[0],home[0]))
            if catalog:
                sql('DELETE FROM webos_teams.project WHERE (business,project)=(%s,%s)',(team,target))
            assert not one('SELECT EXISTS(SELECT FROM webos_teams.project WHERE project=%s)',target)

            charge=str(uuid4())
            one('SELECT webos_credit.finish_signup(%s)',manager[0])
            one("SELECT webos_ledger.reserve_charge(%s,%s,9801,'Synthetic prior charge')",charge,manager[0])
            one("SELECT webos_ledger.finish_charge(%s,%s,'posted')",charge,manager[0])
            due=one('UPDATE webos_credit.account_lifetime SET paid_through='
                    'floor(extract(epoch FROM clock_timestamp()))-60 WHERE subject=%s RETURNING paid_through',manager[0])
            with db.transaction():
                sql('SET LOCAL ROLE webos_live_renewal')
                assert one('SELECT webos_credit.process_due(%s,%s)',manager[0],due)=='retiring'
                assert one('SELECT webos_credit.process_due(%s,%s)',manager[0],due)=='skipped'
                sql('RESET ROLE')
            swept=purge()
            assert (swept['removed'],swept['content'],swept['deferred'])==(1,2,0),swept
            assert not one('SELECT EXISTS(SELECT FROM webos_files.content WHERE digest IN (%s,%s))',private_digest,draft_digest)
            assert not one('SELECT EXISTS(SELECT FROM webos_assets.snapshot WHERE (subject,item)=(%s,%s))',manager[0],personal[0])
            assert sql('SELECT ordinal FROM webos_files.revision WHERE (subject,id)=(%s,%s) ORDER BY ordinal',
                       (manager[0],offered[0])).fetchall()==[(2,),(3,)]
            results.append('Private inventory and unissued draft facts and attachment bytes are removed')

            retry=purge()
            assert retry==dict(removed=0,directories=0,content=0,preserved=swept['preserved'],deferred=0),retry
            results.append('Asset Register cleanup is idempotent')
            for before,receipt in ((home,edit),(offered,proposal)):
                assert sql("""
                    SELECT b.token,b.digest,a.token,a.digest,r.actor,
                           encode(sha256(webos_files.revision_bytes(a.subject,a.id,a.ordinal)),'hex')
                    FROM webos_teams.submission s JOIN webos_exchange.revision_info b ON b.revision=s.base
                    JOIN webos_exchange.revision_info a ON a.revision=s.accepted
                    JOIN webos_files.revision r ON (r.subject,r.id,r.ordinal)=(a.subject,a.id,a.ordinal)
                    WHERE (b.subject,b.id,b.ordinal)=(%s,%s,%s)
                    """,(manager[0],*before[:2])).fetchall()==[
                        (token(before),before[2],f'{before[0]}.{before[1]+1}',receipt[2],worker[0],receipt[2])
                    ]
            results.append('Signed repair receipts keep the exact accepted digest and actor even after a project closes')
            with session(manager,ready=False):
                deny('Retired owner cannot reopen their Files through the prior session','42501',
                     lambda:one('SELECT webos_files.open_home()'))
            with session(worker):
                assert (retiring,'read') in projects()
                reopened='Equipment after retirement.assetregister'
                take(surviving,reopened,uuid4())
                after=info(reopened)
                assert after[2]==proposal[2] and read(reopened,after)==repaired
                assert read(new_copy,proposal)==repaired
                deny('Retirement converts the former edit grant to read-only','42501',
                     lambda:submit(surviving,new_copy,proposal,offered))
                deny('Known closed project ID cannot recover a new copy','42501',
                     lambda:take(target,'Closed equipment register.assetregister',uuid4()))
            original=b64decode(clean['assets'][0]['attachments'][0]['data'],validate=True)
            assert one('SELECT bytes FROM webos_files.content WHERE digest=%s',sha256(original).hexdigest())==original
            results.append('Authorized archive copy retains the full equipment history and original attachment')
            with session(other):
                assert read(name,collision)==clean
                deny('The unrelated owner still cannot open the shared register','42501',
                     lambda:take(surviving,'Unrelated equipment archive.assetregister',uuid4()))
            sql('SET CONSTRAINTS ALL IMMEDIATE')
        db.rollback()
    return results
