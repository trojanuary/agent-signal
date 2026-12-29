# Stands in for Claude's API while the hero loop is recorded, so real Claude Code sessions can run
# without a login. Each session's prompt picks its canned replies; everything else is Claude Code itself.
#   python3 scripts/hero-api.py    then, in each tab:
#   ANTHROPIC_BASE_URL=http://127.0.0.1:8123 ANTHROPIC_API_KEY=demo claude "<one of the prompts below>"
import json
from http.server import BaseHTTPRequestHandler
from socketserver import ThreadingTCPServer

QUESTION = {'questions': [{
    'question': 'Delete the 3 pages nothing links to?', 'header': 'Old pages', 'multiSelect': False,
    'options': [{'label': 'Yes, delete them', 'description': 'old-setup.md, beta-notes.md and faq-2024.md'},
                {'label': 'No, keep them', 'description': 'Leave the pages where they are'}]}]}

# prompt: the title, then one reply per turn: text, and the tool to use
SESSIONS = {
    'Retry failed webhooks three times': ('Retry failed webhooks', [
        ("The retries are in, with a test for each case. I'll run the tests.",
         ('Bash', {'command': 'npm test -- webhooks', 'description': 'Run the webhook tests'})),
        ('All 9 tests pass. Failed webhooks are now retried three times.', None)]),
    'Fix the broken links': ('Fix broken links', [
        ('I fixed the 9 broken links. Three pages have nothing linking to them.', ('AskUserQuestion', QUESTION)),
        ('Done.', None)]),
    'Move the token check into one place': ('Refactor the auth middleware', [
        ('The token check is in one place now. Running the full test suite.',
         ('Bash', {'command': 'npm test', 'description': 'Run all tests'})),
        ('Everything passes.', None)]),
}

def text_of(message):
    content = message['content']
    return content if isinstance(content, str) else ' '.join(b.get('text', '') for b in content)

def reply(request):
    """The text and tool call to answer with."""
    messages = request['messages']
    said = ' '.join(text_of(m) for m in messages)
    title, turns = next((s for prompt, s in SESSIONS.items() if prompt in said), ('Session', [('Ready.', None)]))
    if not any(t.get('name') == 'Bash' for t in request.get('tools', [])):   # Claude Code asks for a session title
        return json.dumps({'title': title}), None
    return turns[min(sum(m['role'] == 'assistant' for m in messages), len(turns) - 1)]

class API(BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'

    def do_POST(self):
        request = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        if 'count_tokens' in self.path: return self.send('application/json', json.dumps({'input_tokens': 100}))
        text, tool = reply(request)
        blocks = [({'type': 'text', 'text': ''}, {'type': 'text_delta', 'text': text})]
        if tool:
            blocks.append(({'type': 'tool_use', 'id': 'toolu_' + str(len(request['messages'])), 'name': tool[0], 'input': {}},
                           {'type': 'input_json_delta', 'partial_json': json.dumps(tool[1])}))
        usage = {'input_tokens': 100, 'output_tokens': 50}
        stop = 'tool_use' if tool else 'end_turn'
        message = {'id': 'msg_demo', 'type': 'message', 'role': 'assistant', 'model': request['model'], 'usage': usage}
        if not request.get('stream'):
            content = [{'type': 'text', 'text': text}]
            return self.send('application/json', json.dumps({**message, 'content': content, 'stop_reason': stop, 'stop_sequence': None}))
        events = [{'type': 'message_start', 'message': {**message, 'content': [], 'stop_reason': None, 'stop_sequence': None}}]
        for i, (start, delta) in enumerate(blocks):
            events += [{'type': 'content_block_start', 'index': i, 'content_block': start},
                       {'type': 'content_block_delta', 'index': i, 'delta': delta},
                       {'type': 'content_block_stop', 'index': i}]
        events += [{'type': 'message_delta', 'delta': {'stop_reason': stop, 'stop_sequence': None}, 'usage': usage},
                   {'type': 'message_stop'}]
        self.send('text/event-stream', ''.join(f"event: {e['type']}\ndata: {json.dumps(e)}\n\n" for e in events))

    def send(self, kind, body):
        self.send_response(200)
        self.send_header('Content-Type', kind)
        self.send_header('Content-Length', str(len(body.encode())))
        self.end_headers()
        self.wfile.write(body.encode())

    def log_message(self, *args): pass

ThreadingTCPServer.allow_reuse_address = True
ThreadingTCPServer(('127.0.0.1', 8123), API).serve_forever()
