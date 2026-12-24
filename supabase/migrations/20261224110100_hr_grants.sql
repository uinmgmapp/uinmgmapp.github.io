-- the new tables are read through security-invoker views, so the signed-in role needs select (row rules still apply)
grant select on people.leave_allowances, people.holidays, people.lifecycle_templates, people.lifecycle_tasks, people.change_requests to authenticated;
