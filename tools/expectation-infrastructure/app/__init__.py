"""The Expectation Infrastructure app.

Four layers, and the boundaries between them are the point:

    main.py         HTTP. Routes, request models, and the one origin that serves the
                    front end alongside the API.
    console_api.py  Everything behind Basic auth — the consultant's side. Nothing here
                    is reachable from an employee's interview link.
    interview.py    The capture agent: the protocol, the tool definitions, and the
                    turn loop. The moat.
    writers.py      One call per tool into the ei.record_* functions, and nothing else.
    db.py           The connection pool. Nothing above it knows about psycopg.

The invariants are not in this package. They live in Postgres, because the sweep skill
writes to the same graph over the Supabase MCP and a rule that lives in one caller is
not a rule. See db/README.md.
"""
