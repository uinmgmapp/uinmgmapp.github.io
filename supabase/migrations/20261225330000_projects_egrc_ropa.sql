-- eGRC data inventory: the start event says whether staff handle personal data (questions pd, spd) and carries each answer's key,
-- so eGRC can add a processing activity for projects that handle personal data (the user chose this on 25 Dec 2026).
do $p$
declare d text := pg_get_functiondef('public.pm_commence(uuid,date,text)'::regprocedure);
begin
  if position('''personal_data''' in d) > 0 then return; end if;
  if position('jsonb_build_object(''q'', q.q,' in d) = 0 or position('''risk_level'', x.risk_level,' in d) = 0 then raise exception 'pm_commence changed'; end if;
  d := replace(d, 'jsonb_build_object(''q'', q.q,', 'jsonb_build_object(''key'', q.key, ''q'', q.q,');
  d := replace(d, '''risk_level'', x.risk_level,', '''risk_level'', x.risk_level, ''personal_data'', coalesce(x.security -> ''pd'' ->> ''a'', '''') = ''yes'' or coalesce(x.security -> ''spd'' ->> ''a'', '''') = ''yes'',
      ''sensitive_data'', coalesce(x.security -> ''spd'' ->> ''a'', '''') = ''yes'', ''contract_end'', x.contract_end,
      ''units'', (select coalesce(jsonb_agg(u.name order by u.code), ''[]'') from people.units u where u.id = any (x.unit_ids)),');
  execute d;
end $p$;
