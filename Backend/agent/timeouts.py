"""How long each kind of call may take, in seconds. One place, so the numbers stay lined up.

The app waits for an answer, and every call the backend makes must finish before the app gives up.

    The app waits       150s for an analysis (it may research the web on a first run)
                         30s for everything else (ingredient explanations, product lists use 20s)
    Cloud Run allows    160s per request (deploy with --timeout 160, see Backend/docs/CLOUD_RUN.md)

So the backend's own limits are:

    AI_CALL_SECONDS         one AI call that answers from what we send it (analysis, name matching,
                            explanations). It must fit inside the app's 30s after sign-in and database reads.
    RESEARCH_CALL_SECONDS   one AI call that searches the web. It is shorter than the app's 150s wait, so a
                            slow call fails cleanly with an honest "not checked" instead of being cut off.
    PAGE_FETCH_SECONDS      opening one web page to confirm a quote.

Retries are not handled here (issue #46).
"""

AI_CALL_SECONDS = 20.0
RESEARCH_CALL_SECONDS = 120.0
PAGE_FETCH_SECONDS = 20.0
