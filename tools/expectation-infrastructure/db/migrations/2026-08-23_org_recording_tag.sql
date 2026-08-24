-- ei_org_recording_tag
--
-- An org is resolved by email domain, which works for mail and documents because a
-- domain is stamped on them. Recordings carry no such thing: Plaud exposes no folder,
-- tag or label over its API — verified 23 August against the live account — and the only
-- handles on a recording are its id, its name, its timestamps and the serial number of
-- the device that made it.
--
-- So client scoping for recordings runs on the one field a human controls: the name.
-- `recording_tag` is the token to look for in it, and `list_files(query = tag)` is the
-- whole mechanism.
--
-- It is deliberately not derived from the org's name. Names arrive spelled six ways and
-- a substring match on "Rupture" would sweep in every recording that happens to use the
-- word. An explicit token is a decision somebody made once, which is the only kind worth
-- matching on.

begin;

alter table ei.org add column if not exists recording_tag text;

-- A tag that matches two clients is worse than no tag at all: it would file one
-- company's calls under another, and attributed beliefs cannot simply be moved
-- afterwards. Refuse the collision at the point of writing.
create unique index if not exists org_recording_tag_uq
  on ei.org (lower(recording_tag))
  where recording_tag is not null;

comment on column ei.org.recording_tag is
  'The token to look for in a recording title when scoping a sweep to this client. '
  'Recordings carry no domain, so this is the substitute — set by hand, matched with '
  'list_files(query = ...), and unique across orgs because a tag that matches two '
  'clients files one company''s calls under another.';

commit;
