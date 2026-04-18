-- 006_extend_schema.sql
-- Adds columns and tables to support: Google/Phone auth profile, PDF-to-CBT, NTA exam modes,
-- Elite Audit (A/B/C matrix), AI Progress Sensei, Admin console.

-- ---------- PROFILES: richer profile data ----------
alter table public.profiles add column if not exists phone text;
alter table public.profiles add column if not exists avatar_url text;
alter table public.profiles add column if not exists role text default 'user' check (role in ('user', 'admin'));
alter table public.profiles add column if not exists target_rank int;
alter table public.profiles add column if not exists target_exam_year int;
alter table public.profiles add column if not exists bio text;
alter table public.profiles add column if not exists class_level text check (class_level in ('11','12','dropper','other'));

-- Map phone to profile via trigger handler update
create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  insert into public.profiles (id, full_name, exam_track, phone, avatar_url)
  values (
    new.id,
    coalesce(new.raw_user_meta_data ->> 'full_name',
             new.raw_user_meta_data ->> 'name',
             null),
    coalesce(new.raw_user_meta_data ->> 'exam_track', null),
    coalesce(new.raw_user_meta_data ->> 'phone',
             new.phone,
             null),
    coalesce(new.raw_user_meta_data ->> 'avatar_url',
             new.raw_user_meta_data ->> 'picture',
             null)
  )
  on conflict (id) do update set
    full_name = coalesce(public.profiles.full_name, excluded.full_name),
    avatar_url = coalesce(public.profiles.avatar_url, excluded.avatar_url),
    phone = coalesce(public.profiles.phone, excluded.phone);

  return new;
end;
$$;

-- ---------- CUSTOM TESTS: from PDF upload or admin-seeded ----------
create table if not exists public.custom_tests (
  id uuid primary key default gen_random_uuid(),
  user_id uuid references auth.users(id) on delete cascade, -- null if global/admin-owned
  title text not null,
  description text,
  exam_mode text not null default 'jee_main' check (exam_mode in ('jee_main', 'jee_advanced', 'neet', 'practice')),
  duration_minutes int not null default 180,
  total_questions int not null default 0,
  total_marks numeric default 0,
  pdf_url text,
  status text not null default 'processing' check (status in ('processing', 'ready', 'failed')),
  error_message text,
  is_global boolean default false,
  cover_color text default 'indigo',
  created_at timestamptz default now()
);

create index if not exists custom_tests_user_idx on public.custom_tests(user_id);
create index if not exists custom_tests_global_idx on public.custom_tests(is_global);

-- ---------- CUSTOM QUESTIONS: inline per-test question bank ----------
create table if not exists public.custom_questions (
  id uuid primary key default gen_random_uuid(),
  test_id uuid not null references public.custom_tests(id) on delete cascade,
  display_order int not null,
  question_text text not null, -- supports $...$ and $$...$$ latex
  question_type text not null default 'single' check (question_type in ('single', 'multi', 'integer')),
  options jsonb, -- array of strings for single/multi
  correct_index int, -- for single
  correct_indices jsonb, -- for multi (array of ints)
  integer_answer numeric, -- for integer type
  solution_text text,
  image_url text,
  difficulty text default 'medium' check (difficulty in ('easy', 'medium', 'hard')),
  subject text,
  topic text,
  subtopic text,
  positive_marks numeric default 4,
  negative_marks numeric default 1
);

create index if not exists custom_questions_test_idx on public.custom_questions(test_id);

-- ---------- TEST SESSIONS: user's attempts at a test ----------
create table if not exists public.test_sessions (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  test_id uuid references public.custom_tests(id) on delete cascade,
  exam_mode text default 'jee_main' check (exam_mode in ('jee_main', 'jee_advanced', 'neet', 'practice')),
  started_at timestamptz default now(),
  completed_at timestamptz,
  duration_seconds int default 0,
  score numeric default 0,
  max_score numeric default 0,
  accuracy numeric default 0,
  correct_count int default 0,
  incorrect_count int default 0,
  skipped_count int default 0,
  status text default 'in_progress' check (status in ('in_progress', 'completed', 'abandoned'))
);

create index if not exists test_sessions_user_idx on public.test_sessions(user_id);
create index if not exists test_sessions_test_idx on public.test_sessions(test_id);

-- ---------- SESSION ANSWERS ----------
create table if not exists public.session_answers (
  id uuid primary key default gen_random_uuid(),
  session_id uuid not null references public.test_sessions(id) on delete cascade,
  question_id uuid not null references public.custom_questions(id) on delete cascade,
  selected_index int,
  selected_indices jsonb,
  integer_response numeric,
  time_taken_sec int default 0,
  is_correct boolean,
  is_skipped boolean default false,
  is_marked_for_review boolean default false,
  error_category text check (error_category in ('A', 'B', 'C')),
  marks_awarded numeric default 0,
  answered_at timestamptz default now(),
  unique(session_id, question_id)
);

create index if not exists session_answers_session_idx on public.session_answers(session_id);

-- ---------- AI AUDITS ----------
create table if not exists public.ai_audits (
  id uuid primary key default gen_random_uuid(),
  session_id uuid unique not null references public.test_sessions(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  category_a_count int default 0, -- conceptual
  category_b_count int default 0, -- wrong-track
  category_c_count int default 0, -- calculation
  predicted_percentile numeric,
  predicted_rank int,
  summary text,
  weakness_list jsonb default '[]'::jsonb,
  strengths_list jsonb default '[]'::jsonb,
  time_sink_question_ids jsonb default '[]'::jsonb,
  created_at timestamptz default now()
);

-- ---------- RLS policies ----------
alter table public.custom_tests enable row level security;
alter table public.custom_questions enable row level security;
alter table public.test_sessions enable row level security;
alter table public.session_answers enable row level security;
alter table public.ai_audits enable row level security;

drop policy if exists custom_tests_select on public.custom_tests;
create policy custom_tests_select on public.custom_tests for select using (
  is_global = true or user_id = auth.uid()
);
drop policy if exists custom_tests_insert on public.custom_tests;
create policy custom_tests_insert on public.custom_tests for insert with check (
  user_id = auth.uid()
  or exists (select 1 from public.profiles p where p.id = auth.uid() and p.role = 'admin')
);
drop policy if exists custom_tests_update on public.custom_tests;
create policy custom_tests_update on public.custom_tests for update using (
  user_id = auth.uid()
  or exists (select 1 from public.profiles p where p.id = auth.uid() and p.role = 'admin')
);
drop policy if exists custom_tests_delete on public.custom_tests;
create policy custom_tests_delete on public.custom_tests for delete using (
  user_id = auth.uid()
  or exists (select 1 from public.profiles p where p.id = auth.uid() and p.role = 'admin')
);

drop policy if exists custom_questions_select on public.custom_questions;
create policy custom_questions_select on public.custom_questions for select using (
  exists (
    select 1 from public.custom_tests t
    where t.id = test_id and (t.is_global = true or t.user_id = auth.uid())
  )
);
drop policy if exists custom_questions_insert on public.custom_questions;
create policy custom_questions_insert on public.custom_questions for insert with check (
  exists (
    select 1 from public.custom_tests t
    where t.id = test_id
      and (t.user_id = auth.uid()
           or exists (select 1 from public.profiles p where p.id = auth.uid() and p.role = 'admin'))
  )
);
drop policy if exists custom_questions_update on public.custom_questions;
create policy custom_questions_update on public.custom_questions for update using (
  exists (
    select 1 from public.custom_tests t
    where t.id = test_id
      and (t.user_id = auth.uid()
           or exists (select 1 from public.profiles p where p.id = auth.uid() and p.role = 'admin'))
  )
);

drop policy if exists test_sessions_select on public.test_sessions;
create policy test_sessions_select on public.test_sessions for select using (user_id = auth.uid());
drop policy if exists test_sessions_insert on public.test_sessions;
create policy test_sessions_insert on public.test_sessions for insert with check (user_id = auth.uid());
drop policy if exists test_sessions_update on public.test_sessions;
create policy test_sessions_update on public.test_sessions for update using (user_id = auth.uid());

drop policy if exists session_answers_select on public.session_answers;
create policy session_answers_select on public.session_answers for select using (
  exists (select 1 from public.test_sessions s where s.id = session_id and s.user_id = auth.uid())
);
drop policy if exists session_answers_insert on public.session_answers;
create policy session_answers_insert on public.session_answers for insert with check (
  exists (select 1 from public.test_sessions s where s.id = session_id and s.user_id = auth.uid())
);
drop policy if exists session_answers_update on public.session_answers;
create policy session_answers_update on public.session_answers for update using (
  exists (select 1 from public.test_sessions s where s.id = session_id and s.user_id = auth.uid())
);

drop policy if exists ai_audits_select on public.ai_audits;
create policy ai_audits_select on public.ai_audits for select using (user_id = auth.uid());
drop policy if exists ai_audits_insert on public.ai_audits;
create policy ai_audits_insert on public.ai_audits for insert with check (user_id = auth.uid());
drop policy if exists ai_audits_update on public.ai_audits;
create policy ai_audits_update on public.ai_audits for update using (user_id = auth.uid());
