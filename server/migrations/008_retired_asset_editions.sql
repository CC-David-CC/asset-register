BEGIN;

CREATE FUNCTION webos_assets.purge_editions(editions bigint[]) RETURNS text[]
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE digests text[];
BEGIN
    SELECT array_agg(DISTINCT digest) INTO digests FROM webos_assets.attachment WHERE snapshot=ANY(editions);
    DELETE FROM webos_assets.loan WHERE snapshot=ANY(editions);
    DELETE FROM webos_assets.placement WHERE snapshot=ANY(editions);
    DELETE FROM webos_assets.transfer WHERE snapshot=ANY(editions);
    DELETE FROM webos_assets.event WHERE snapshot=ANY(editions);
    DELETE FROM webos_assets.attachment WHERE snapshot=ANY(editions);
    DELETE FROM webos_assets.equipment WHERE snapshot=ANY(editions);
    DELETE FROM webos_assets.site WHERE snapshot=ANY(editions);
    DELETE FROM webos_assets.snapshot WHERE snapshot=ANY(editions);
    RETURN digests;
END;
$$;

CREATE FUNCTION webos_assets.purge_private_project(who text, file_id uuid) RETURNS text[]
LANGUAGE sql SET search_path=pg_catalog AS $$
    SELECT webos_assets.purge_editions(array_agg(snapshot))
    FROM webos_assets.snapshot WHERE (subject,item)=(who,file_id);
$$;

-- Accepted team submissions and working copies pin the exact ordinals through
-- Files. An ordinary private register has no separate custody receipt table.
CREATE FUNCTION webos_assets.purge_unreferenced_editions(who text, file_id uuid, protected bigint[])
RETURNS TABLE(ordinals bigint[], attachments text[], pending boolean)
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE editions bigint[];
BEGIN
    SELECT array_agg(r.ordinal) FILTER (WHERE s.snapshot IS NOT NULL AND NOT kept),
           array_agg(s.snapshot) FILTER (WHERE s.snapshot IS NOT NULL AND NOT kept),
           coalesce(bool_or(s.snapshot IS NULL AND NOT kept),false)
    INTO ordinals,editions,pending
    FROM webos_files.revision r
    LEFT JOIN webos_assets.snapshot s ON (s.subject,s.item,s.ordinal)=(r.subject,r.id,r.ordinal)
    CROSS JOIN LATERAL (SELECT r.ordinal=ANY(protected) AS kept) scope
    WHERE (r.subject,r.id)=(who,file_id);
    attachments:=webos_assets.purge_editions(editions);
    RETURN NEXT;
END;
$$;

REVOKE ALL ON FUNCTION webos_assets.purge_editions(bigint[]),webos_assets.purge_private_project(text,uuid),
    webos_assets.purge_unreferenced_editions(text,uuid,bigint[]) FROM PUBLIC;
INSERT INTO webos_files.private_project_cleanup(app,function_schema,function_name,edition_function)
VALUES('asset-register','webos_assets','purge_private_project','purge_unreferenced_editions');

COMMIT;
