-- Training lessons: a slide can be a whole uploaded page (a page of the team's own PDF slides, or a slide picture).
alter table trn.lesson_slides drop constraint if exists lesson_slides_layout_check;
alter table trn.lesson_slides add constraint lesson_slides_layout_check check (layout in ('title', 'points', 'picture', 'quote', 'full'));
