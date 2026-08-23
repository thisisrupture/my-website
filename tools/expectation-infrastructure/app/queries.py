"""Read model. Everything the front end needs comes from these, and they lean on
the views in the ei schema rather than reimplementing the logic in Python."""

from .db import fetch_all, fetch_one

MAP_JSON = """
select jsonb_build_object(
  'generated_at', to_char(now(),'YYYY-MM-DD HH24:MI'),
  'org', (select name from ei.org where id = %(org)s),
  'depth', (select jsonb_agg(to_jsonb(d) - 'org_id')
              from ei.v_depth_by_scope d where d.org_id = %(org)s),
  'nodes', (
    select jsonb_agg(x order by x->>'id')
    from (
      select jsonb_build_object(
        'id', n.key,
        'name', n.name,
        'purpose', n.purpose,
        'root', c.is_root,
        'weak', n.confidence = 'low',
        'owner', c.owner,
        'performed_by', c.performed_by,
        'department', dep.name,
        'note', n.notes,
        'parents', (select jsonb_agg(p2.key) from ei.node_parent np
                      join ei.node p2 on p2.id = np.parent_id where np.child_id = n.id),
        'assets', (select jsonb_agg(distinct a.name || ' — ' || a.format)
                     from ei.edge x join ei.asset a on a.id = x.asset_id
                     where x.to_node = n.id or x.from_node = n.id),
        'frameworks', (select jsonb_agg(f.name) from ei.node_framework nf
                         join ei.framework f on f.id = nf.framework_id where nf.node_id = n.id),
        'derived', (select jsonb_build_object('autonomy', d.autonomy, 'call', d.human_call,
                                              'computed', d.computed)
                      from ei.derived_draft d where d.node_id = n.id),
        'exps', (
          select jsonb_agg(jsonb_build_object(
            'k', e.kind, 's', e.statement, 'band', e.band, 'c', e.confidence,
            'h', r.name, 'cons', e.consensus, 'contested', e.contested,
            'a', ar.slug, 'testable', e.testable, 'n', e.notes) order by e.kind)
          from ei.expectation e
          left join ei.actor r on r.id = e.held_by
          left join ei.archetype ar on ar.id = e.archetype_id
          where e.node_id = n.id and e.valid_to is null)
      ) as x
      from ei.node n
      join ei.v_coverage c on c.node_id = n.id
      left join ei.department dep on dep.id = n.department_id
      where n.org_id = %(org)s
    ) t),
  'edges', (
    select jsonb_agg(jsonb_build_object('f', f.key, 't', t.key, 'ty', x.edge_type,
                                        'c', x.confidence, 'note', x.notes) order by f.key)
    from ei.edge x
    join ei.node f on f.id = x.from_node
    join ei.node t on t.id = x.to_node
    where x.org_id = %(org)s),
  'gaps', (
    select jsonb_agg(jsonb_build_object('key', g.key, 'rule', g.rule,
                                        'q', g.question, 'w', g.why, 'name', g.node_name,
                                        'lev', g.leverage, 'dep', g.dependents,
                                        'desc', g.descendants, 'con', g.contested,
                                        'unowned', g.decision_unowned,
                                        'who', g.who_would_know, 'why_them', g.who_would_know_basis)
             order by g.leverage desc, g.key, g.rule)
    from ei.v_gaps g where g.org_id = %(org)s),
  'discovery', (select jsonb_agg(to_jsonb(v) - 'org_id' - 'session_id')
                  from ei.v_discovery v where v.org_id = %(org)s),
  'archetypes', (select count(*) from ei.archetype)
) as data
"""


def map_json(org_id: str) -> dict:
    row = fetch_one(MAP_JSON, {"org": org_id})
    return row["data"] if row else {}


def gaps(org_id: str, limit: int = 12) -> list[dict]:
    """Ranked by structural leverage — how much rides on the node — rather than by a
    number typed against each rule. ei.v_gaps carries the components too, so the order
    can be checked rather than believed."""
    return fetch_all(
        "select key, node_id, node_name, rule, question, why, leverage, dependents, descendants, "
        "contested, decision_unowned, who_would_know, who_would_know_basis, "
        "who_would_know_id from ei.v_gaps "
        "where org_id = %s order by leverage desc, key, rule limit %s",
        (org_id, limit),
    )


def orgs() -> list[dict]:
    return fetch_all("select id, name, sector from ei.org order by name")


def departments(org_id: str) -> list[dict]:
    return fetch_all(
        "select id, name, remit from ei.department where org_id = %s order by name", (org_id,)
    )


def actors(org_id: str) -> list[dict]:
    return fetch_all(
        "select a.id, a.name, a.actor_kind, a.job_title, d.name as department "
        "from ei.actor a left join ei.department d on d.id = a.department_id "
        "where a.org_id = %s order by a.actor_kind, a.name",
        (org_id,),
    )


def nodes(org_id: str) -> list[dict]:
    return fetch_all(
        "select key, name, purpose from ei.node where org_id = %s order by key", (org_id,)
    )


def archetypes() -> list[dict]:
    return fetch_all("select slug, kind, pattern_statement from ei.archetype order by slug")


def session_summary(session_id: str) -> dict | None:
    return fetch_one(
        "select * from ei.v_discovery where session_id = %s", (session_id,)
    )
