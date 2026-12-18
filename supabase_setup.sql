create table if not exists public.registrations (
    id uuid primary key default gen_random_uuid(),
    team_name text not null,
    team_members text[] not null default '{}'::text[],
    contact_name text not null,
    phone text not null,
    line_id text not null,
    activity_type text not null check (activity_type in ('3v3', '1v1', 'crossbar')),
    age_group text not null,
    amount_thb numeric(10, 2) not null check (
        case
            when activity_type = '3v3' and age_group = 'u8_3v3' then amount_thb = 600
            when activity_type = '3v3' and age_group = 'u10_3v3' then amount_thb = 700
            when activity_type = '3v3' and age_group = 'u12_3v3' then amount_thb = 800
            when activity_type = '3v3' and age_group = '13-15_3v3' then amount_thb = 1200
            when activity_type = '3v3' and age_group = '16-18_3v3' then amount_thb = 1800
            when activity_type = '3v3' and age_group = '19-23_3v3' then amount_thb = 2400
            when activity_type = '3v3' and age_group = 'open_3v3' then amount_thb = 3200
            when activity_type = '1v1' and age_group = '8-10_1v1' then amount_thb = 40
            when activity_type = '1v1' and age_group = 'u12_1v1' then amount_thb = 50
            when activity_type = '1v1' and age_group = '13-15_1v1' then amount_thb = 60
            when activity_type = '1v1' and age_group = '16-18_1v1' then amount_thb = 80
            when activity_type = '1v1' and age_group = '19-23_1v1' then amount_thb = 100
            when activity_type = '1v1' and age_group = 'open_1v1' then amount_thb = 200
            when activity_type = 'crossbar' and age_group = '8-12_cb' then amount_thb = 40
            when activity_type = 'crossbar' and age_group = '13-15_cb' then amount_thb = 60
            when activity_type = 'crossbar' and age_group = '16-18_cb' then amount_thb = 80
            when activity_type = 'crossbar' and age_group = '19-23_cb' then amount_thb = 100
            when activity_type = 'crossbar' and age_group = 'open_cb' then amount_thb = 200
            else false
        end
    ),
    slip_path text not null,
    created_at timestamptz not null default now()
);

create table if not exists public.registration_settings (
    id smallint primary key check (id = 1),
    deadline_at timestamptz not null
);

insert into public.registration_settings (id, deadline_at)
values (1, timestamptz '2026-12-19 00:00:00+07')
on conflict (id) do nothing;

alter table public.registration_settings enable row level security;
revoke all on public.registration_settings from public, anon, authenticated;
grant select on public.registration_settings to anon, authenticated;

drop policy if exists "Anyone can view registration deadline" on public.registration_settings;
create policy "Anyone can view registration deadline"
    on public.registration_settings
    for select
    to anon, authenticated
    using (true);

create or replace function public.enforce_registration_deadline()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
    registration_deadline timestamptz;
begin
    select settings.deadline_at
    into strict registration_deadline
    from public.registration_settings as settings
    where settings.id = 1;

    if clock_timestamp() >= registration_deadline then
        raise exception 'Registration closed'
            using errcode = 'P0001';
    end if;
    return new;
end;
$$;

drop trigger if exists enforce_registration_deadline on public.registrations;
create trigger enforce_registration_deadline
    before insert on public.registrations
    for each row
    execute function public.enforce_registration_deadline();

alter table public.registrations
    add column if not exists payment_status text not null default 'pending';
alter table public.registrations
    add column if not exists admin_note text not null default '';
alter table public.registrations
    add column if not exists reviewed_at timestamptz;
alter table public.registrations
    add column if not exists reviewed_by uuid references auth.users(id) on delete set null;
alter table public.registrations
    add column if not exists team_members text[] not null default '{}'::text[];
alter table public.registrations
    add column if not exists team_member_phones text[] not null default '{}'::text[];

alter table public.registrations
    drop constraint if exists registrations_team_members_count_check;
alter table public.registrations
    add constraint registrations_team_members_count_check
    check (
        (activity_type = '3v3' and cardinality(team_members) in (0, 6))
        or (activity_type in ('1v1', 'crossbar') and cardinality(team_members) = 0)
    ) not valid;

alter table public.registrations
    drop constraint if exists registrations_team_member_phones_count_check;
alter table public.registrations
    add constraint registrations_team_member_phones_count_check
    check (
        (activity_type = '3v3' and cardinality(team_member_phones) in (0, 6))
        or (activity_type in ('1v1', 'crossbar') and cardinality(team_member_phones) = 0)
    ) not valid;

create or replace function public.validate_registration_team_members()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
    if new.activity_type = '3v3' then
        if cardinality(new.team_members) <> 6
            or exists (
                select 1
                from unnest(new.team_members) as members(member_name)
                where btrim(members.member_name) = ''
            )
            or exists (
                select 1
                from unnest(new.team_members) as members(member_name)
                group by lower(regexp_replace(btrim(members.member_name), '\s+', ' ', 'g'))
                having count(*) > 1
            ) then
            raise exception '3v3 registrations require six unique non-empty team member names'
                using errcode = '23514';
        end if;

        if cardinality(new.team_member_phones) <> 6
            or exists (
                select 1
                from unnest(new.team_member_phones) as phones(member_phone)
                where btrim(phones.member_phone) <> ''
                    and btrim(phones.member_phone) !~ '^[0-9]{9,10}$'
            )
            or exists (
                select 1
                from unnest(new.team_member_phones) as phones(member_phone)
                where btrim(phones.member_phone) <> ''
                group by btrim(phones.member_phone)
                having count(*) > 1
            )
            or (
                select count(*)
                from unnest(new.team_member_phones) as phones(member_phone)
                where btrim(phones.member_phone) ~ '^[0-9]{9,10}$'
            ) < 3 then
            raise exception '3v3 registrations require unique valid phone numbers for at least three team members'
                using errcode = '23514';
        end if;
    end if;

    if new.activity_type in ('1v1', 'crossbar')
        and (cardinality(new.team_members) <> 0 or cardinality(new.team_member_phones) <> 0) then
        raise exception 'Individual registrations cannot include team member details'
            using errcode = '23514';
    end if;

    return new;
end;
$$;

drop trigger if exists validate_registration_team_members on public.registrations;
create trigger validate_registration_team_members
    before insert or update of activity_type, team_members, team_member_phones
    on public.registrations
    for each row
    execute function public.validate_registration_team_members();

alter table public.registrations
    drop constraint if exists registrations_payment_status_check;
alter table public.registrations
    add constraint registrations_payment_status_check
    check (payment_status in ('pending', 'paid', 'rejected', 'cancelled')) not valid;

alter table public.registrations
    drop constraint if exists registrations_slip_path_matches_registration;
alter table public.registrations
    add constraint registrations_slip_path_matches_registration
    check (
        slip_path ~ (
            '^' || activity_type || '/' || id::text
            || '/slip\.(jpg|png|gif|webp)$'
        )
    ) not valid;

alter table public.registrations enable row level security;

-- Deploy submit-registration before applying this change; public submissions now use the Edge Function.
revoke all on public.registrations from public, anon, authenticated;
revoke insert on public.registrations from public, anon, authenticated;

drop policy if exists "Allow anonymous registration submissions" on public.registrations;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
    'registration-slips',
    'registration-slips',
    false,
    5242880,
    array['image/jpeg', 'image/png', 'image/gif', 'image/webp']
)
on conflict (id) do update
set public = false,
    file_size_limit = excluded.file_size_limit,
    allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "Allow anonymous registration slip uploads" on storage.objects;

-- Admin allowlist: add the UUID of an existing Supabase Auth user.
create table if not exists public.registration_admins (
    user_id uuid primary key references auth.users(id) on delete cascade,
    created_at timestamptz not null default now()
);

alter table public.registration_admins enable row level security;
revoke all on public.registration_admins from public, anon, authenticated;

create or replace function public.is_registration_admin()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
    select exists (
        select 1
        from public.registration_admins
        where user_id = (select auth.uid())
    );
$$;

revoke all on function public.is_registration_admin() from public, anon;
grant execute on function public.is_registration_admin() to authenticated;

grant update (deadline_at) on public.registration_settings to authenticated;
drop policy if exists "Admins can update registration deadline" on public.registration_settings;
create policy "Admins can update registration deadline"
    on public.registration_settings
    for update
    to authenticated
    using ((select public.is_registration_admin()))
    with check ((select public.is_registration_admin()));

grant select on public.registrations to authenticated;
grant update (payment_status, admin_note, reviewed_at, reviewed_by)
    on public.registrations to authenticated;
drop policy if exists "Admins can view registrations" on public.registrations;
create policy "Admins can view registrations"
    on public.registrations
    for select
    to authenticated
    using ((select public.is_registration_admin()));

drop policy if exists "Admins can update registrations" on public.registrations;
create policy "Admins can update registrations"
    on public.registrations
    for update
    to authenticated
    using ((select public.is_registration_admin()))
    with check ((select public.is_registration_admin()));

drop policy if exists "Admins can view registration slips" on storage.objects;
create policy "Admins can view registration slips"
    on storage.objects
    for select
    to authenticated
    using (
        bucket_id = 'registration-slips'
        and (select public.is_registration_admin())
    );

create table if not exists public.registration_admin_audit (
    id bigint generated always as identity primary key,
    registration_id uuid not null references public.registrations(id) on delete cascade,
    admin_user_id uuid references auth.users(id) on delete set null,
    action text not null check (action in ('status_changed', 'note_changed')),
    old_payment_status text,
    new_payment_status text,
    old_admin_note text,
    new_admin_note text,
    created_at timestamptz not null default now()
);

alter table public.registration_admin_audit enable row level security;
revoke all on public.registration_admin_audit from public, anon, authenticated;
grant select on public.registration_admin_audit to authenticated;

drop policy if exists "Admins can view registration audit" on public.registration_admin_audit;
create policy "Admins can view registration audit"
    on public.registration_admin_audit
    for select
    to authenticated
    using ((select public.is_registration_admin()));

create or replace function public.audit_registration_admin_update()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
    if old.payment_status is distinct from new.payment_status then
        insert into public.registration_admin_audit (
            registration_id, admin_user_id, action,
            old_payment_status, new_payment_status,
            old_admin_note, new_admin_note
        )
        values (
            new.id, (select auth.uid()), 'status_changed',
            old.payment_status, new.payment_status,
            old.admin_note, new.admin_note
        );
    end if;
    if old.admin_note is distinct from new.admin_note then
        insert into public.registration_admin_audit (
            registration_id, admin_user_id, action,
            old_payment_status, new_payment_status,
            old_admin_note, new_admin_note
        )
        values (
            new.id, (select auth.uid()), 'note_changed',
            old.payment_status, new.payment_status,
            old.admin_note, new.admin_note
        );
    end if;
    return new;
end;
$$;

drop trigger if exists audit_registration_admin_update on public.registrations;
create trigger audit_registration_admin_update
    after update of payment_status, admin_note on public.registrations
    for each row execute function public.audit_registration_admin_update();

create or replace function public.registration_admin_summary()
returns table (
    activity_type text,
    total_count bigint,
    pending_count bigint,
    paid_count bigint,
    rejected_count bigint,
    cancelled_count bigint,
    total_amount numeric,
    paid_amount numeric,
    pending_amount numeric
)
language sql
stable
security invoker
set search_path = ''
as $$
    select
        r.activity_type,
        count(*)::bigint,
        count(*) filter (where r.payment_status = 'pending')::bigint,
        count(*) filter (where r.payment_status = 'paid')::bigint,
        count(*) filter (where r.payment_status = 'rejected')::bigint,
        count(*) filter (where r.payment_status = 'cancelled')::bigint,
        coalesce(sum(r.amount_thb), 0),
        coalesce(sum(r.amount_thb) filter (where r.payment_status = 'paid'), 0),
        coalesce(sum(r.amount_thb) filter (where r.payment_status = 'pending'), 0)
    from public.registrations r
    where (select public.is_registration_admin())
    group by r.activity_type;
$$;

revoke all on function public.registration_admin_summary() from public, anon;
grant execute on function public.registration_admin_summary() to authenticated;

-- After creating/signing in the admin account under Authentication > Users:
-- select id, email from auth.users where email = 'admin@example.com';
-- insert into public.registration_admins (user_id) values ('<AUTH_USER_UUID>');

notify pgrst, 'reload schema';
