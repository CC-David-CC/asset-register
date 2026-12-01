BEGIN;
-- Reconstruct each device from its own ordered history and attachments.
CREATE OR REPLACE FUNCTION webos_assets.export_native(wanted bigint) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
    SELECT jsonb_build_object('app','asset-register','version',1,'assets',coalesce((
        SELECT jsonb_agg(jsonb_build_object('id',a.id,'name',a.name,'serial',a.serial,'location',a.location,
                          'history',b.events,'attachments',coalesce(f.files,'[]')) ORDER BY a.pos)
          FROM webos_assets.equipment a
          CROSS JOIN LATERAL (
              SELECT jsonb_agg(jsonb_build_object(
                         'kind',e.kind,'at',e.stamp,'condition',e.condition,'note',e.note,
                         'person',coalesce(loan.holder,returned.holder,''),'due',coalesce(loan.due,''))
                     || CASE WHEN destination.id IS NOT NULL OR e.null_site THEN jsonb_build_object('site',destination.wire) ELSE '{}'::jsonb END
                     || CASE WHEN e.kind='transfer' AND origin.id IS NOT NULL OR e.null_origin THEN jsonb_build_object('from_site',origin.wire) ELSE '{}'::jsonb END
                     || CASE WHEN t.pos IS NOT NULL OR e.null_location THEN jsonb_build_object('location',t.location) ELSE '{}'::jsonb END
                     ORDER BY e.pos) AS events
                FROM webos_assets.event_context e
                LEFT JOIN webos_assets.loan loan USING (snapshot,asset,pos)
                LEFT JOIN webos_assets.loan returned ON (returned.snapshot,returned.asset,returned.pos)=(e.snapshot,e.asset,e.prior_op) AND e.kind IN ('return','loss')
                LEFT JOIN webos_assets.placement place ON (place.snapshot,place.asset,place.pos)=(e.snapshot,e.asset,e.current_place)
                LEFT JOIN webos_assets.site_wire destination ON (destination.snapshot,destination.id)=(place.snapshot,place.site)
                LEFT JOIN webos_assets.placement previous ON (previous.snapshot,previous.asset,previous.pos)=(e.snapshot,e.asset,e.prior_place) AND e.kind='transfer'
                LEFT JOIN webos_assets.site_wire origin ON (origin.snapshot,origin.id)=(previous.snapshot,previous.site)
                LEFT JOIN webos_assets.transfer t ON (t.snapshot,t.asset,t.pos)=(e.snapshot,e.asset,e.pos)
               WHERE e.snapshot=a.snapshot AND e.asset=a.id
          ) b
          CROSS JOIN LATERAL (
              SELECT jsonb_agg(jsonb_build_object('id',x.id,'name',x.name,'type',x.media_type,
                      'size',octet_length(c.bytes),'data',replace(encode(c.bytes,'base64'),chr(10),'')) ORDER BY x.pos) AS files
                FROM webos_assets.attachment x JOIN webos_files.content c USING (digest)
               WHERE x.snapshot=a.snapshot AND x.asset=a.id
          ) f
         WHERE a.snapshot=wanted),'[]'))
        || CASE WHEN s.has_project THEN jsonb_build_object('projectId',s.project) ELSE '{}'::jsonb END
        || CASE WHEN s.has_sites THEN jsonb_build_object('sites',coalesce((
                SELECT jsonb_agg(wire ORDER BY pos) FROM webos_assets.site_wire WHERE snapshot=wanted),'[]')) ELSE '{}'::jsonb END
      FROM webos_assets.snapshot s WHERE s.snapshot=wanted
$$;
COMMIT;
