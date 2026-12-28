-- Field tasks: View rights only ever read. Closes the two write paths that did not check Do:
-- scanning in an asset count (group membership was enough) and adding a photo to a job someone could only see.
select app.mig_swap('public.count_mark(uuid,text,boolean,text,text)',
  $o$if c.status <> 'open' then raise exception 'This count is closed.'; end if;$o$,
  $n$if not ((app.in_group(c.group_id) and app.can('field', 'count.do')) or app.can_run_count(c.group_id)) then
    raise exception 'You can see this count but not scan in it.' using errcode = '42501';
  end if;
  if c.status <> 'open' then raise exception 'This count is closed.'; end if;$n$);

select app.mig_swap('public.add_photo(uuid,text,uuid,timestamp with time zone)',
  $o$if not app.can_see_entity(p_entity, p_entity_id) then raise exception 'Record not found.'; end if;$o$,
  $n$if not app.can_see_entity(p_entity, p_entity_id) then raise exception 'Record not found.'; end if;
  if p_entity = 'work_order' and not exists (select 1 from ops.work_orders w where w.id = p_entity_id
       and (w.assignee_id = me or w.created_by = me or app.can('field', app.field_task(w.team) || '.do'))) then
    raise exception 'You can see this job but not add to it.' using errcode = '42501';
  end if;$n$);

-- A ready-made read-only role for overseers such as the GC team. Assigned to nobody.
insert into people.roles (id, name, name_th, description, builtin, platform, rights, defaults)
values ('field.viewer', 'Field viewer', 'ผู้ดูงานภาคสนาม', 'Sees every field task (inspection & PM, patrols, asset counts) without changing anything',
        true, 'field', '{"field":["inspect.view","itpm.view","patrol.view","count.view"]}', '{"field":["inspect.view","itpm.view","patrol.view","count.view"]}')
on conflict (id) do nothing;

-- Count viewers can read the name of a group that has a count, so their count list is not empty.
create policy read_groups_count_view on ops.asset_groups for select to authenticated
  using ((select app.can('field', 'count.view')) and exists (select 1 from ops.asset_counts c where c.group_id = asset_groups.id));
