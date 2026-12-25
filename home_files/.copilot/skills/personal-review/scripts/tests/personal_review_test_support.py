import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
SCRIPTS = ROOT / "scripts"
TESTS = Path(__file__).resolve().parent


def isolated_environment(home, **overrides):
    env = {
        "PATH": os.environ.get("PATH", os.defpath),
        "HOME": str(home),
        "PYTHONDONTWRITEBYTECODE": "1",
        "GIT_CONFIG_GLOBAL": os.devnull,
        "GIT_CONFIG_NOSYSTEM": "1",
    }
    env.update(overrides)
    return env


class TemporaryDirectoryTestCase(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)


def make_private_directory(path):
    path = Path(path)
    path.mkdir(mode=0o700)
    path.chmod(0o700)
    return path


def write_executable(path, source):
    path.write_text(source)
    path.chmod(0o700)


def run_python_script(script, *args, env=None, timeout=None):
    return subprocess.run(
        [sys.executable, "-B", str(script), *map(str, args)],
        env=env,
        capture_output=True,
        text=True,
        timeout=timeout,
    )


def graphql_queries_are_balanced(arguments):
    queries = [argument[6:] for argument in arguments if argument.startswith("query=")]
    return bool(queries) and all(is_balanced_graphql_query(query) for query in queries)


def is_balanced_graphql_query(query):
    depth = 0
    for char in query:
        if char == "{":
            depth += 1
        elif char == "}":
            depth -= 1
            if depth < 0:
                return False
    return depth == 0


def graphql_tokens(query):
    tokens = []
    index = 0
    while index < len(query):
        char = query[index]
        if char.isspace() or char == ",":
            index += 1
        elif char == "#":
            newline = query.find("\n", index)
            index = len(query) if newline < 0 else newline + 1
        elif query.startswith('"""', index):
            index += 3
            while index < len(query):
                if query.startswith('\\"""', index):
                    index += 4
                elif query.startswith('"""', index):
                    index += 3
                    break
                else:
                    index += 1
            tokens.append("<string>")
        elif char == '"':
            index += 1
            while index < len(query):
                if query[index] == "\\":
                    index += 2
                elif query[index] == '"':
                    index += 1
                    break
                else:
                    index += 1
            tokens.append("<string>")
        elif char == "." and query.startswith("...", index):
            tokens.append("...")
            index += 3
        elif char == "_" or char.isalpha():
            end = index + 1
            while end < len(query) and (query[end] == "_" or query[end].isalnum()):
                end += 1
            tokens.append(query[index:end])
            index = end
        else:
            tokens.append(char)
            index += 1
    return tokens


def graphql_name(token):
    return bool(token) and (token[0] == "_" or token[0].isalpha()) and all(
        char == "_" or char.isalnum() for char in token)


def skip_graphql_group(tokens, index, opening, closing):
    depth = 0
    while index < len(tokens):
        if tokens[index] == opening:
            depth += 1
        elif tokens[index] == closing:
            depth -= 1
            if depth == 0:
                return index + 1
        index += 1
    return index


def parse_graphql_selection(tokens, opening):
    fields = {}
    index = opening + 1
    while index < len(tokens) and tokens[index] != "}":
        if tokens[index] == "...":
            index += 1
            inline_fragment = index < len(tokens) and tokens[index] == "on"
            if inline_fragment:
                index += 2
            elif index < len(tokens) and graphql_name(tokens[index]):
                index += 1
            while index < len(tokens) and tokens[index] == "@":
                index += 2
                if index < len(tokens) and tokens[index] == "(":
                    index = skip_graphql_group(tokens, index, "(", ")")
            if inline_fragment and index < len(tokens) and tokens[index] == "{":
                fragment_fields, index = parse_graphql_selection(tokens, index)
                fields.update(fragment_fields)
            continue
        if not graphql_name(tokens[index]):
            index += 1
            continue

        response_key = tokens[index]
        index += 1
        if index < len(tokens) and tokens[index] == ":":
            index += 1
            if index < len(tokens) and graphql_name(tokens[index]):
                index += 1
        if index < len(tokens) and tokens[index] == "(":
            index = skip_graphql_group(tokens, index, "(", ")")
        while index < len(tokens) and tokens[index] == "@":
            index += 2
            if index < len(tokens) and tokens[index] == "(":
                index = skip_graphql_group(tokens, index, "(", ")")

        children = {}
        if index < len(tokens) and tokens[index] == "{":
            children, index = parse_graphql_selection(tokens, index)
        fields[response_key] = children

    return fields, index + (index < len(tokens))


def graphql_selection_tree(query):
    tokens = graphql_tokens(query)
    parens = 0
    for index, lexeme in enumerate(tokens):
        if lexeme == "(":
            parens += 1
        elif lexeme == ")":
            parens -= 1
        elif lexeme == "{" and parens == 0:
            return parse_graphql_selection(tokens, index)[0]
    return {}


def find_graphql_field(fields, name):
    if name in fields:
        return fields[name]
    for children in fields.values():
        found = find_graphql_field(children, name)
        if found is not None:
            return found
    return None


def graphql_selection_fields(query, parent=None):
    fields = graphql_selection_tree(query)
    if isinstance(parent, (tuple, list)):
        for field in parent:
            fields = fields.get(field)
            if fields is None:
                return set()
        return set(fields)
    if parent is None:
        return set(fields)
    nested = find_graphql_field(fields, parent)
    return set(nested) if nested is not None else set()


def fake_gh_environment(calls, **overrides):
    env = isolated_environment(
        Path(calls).parent,
        PYTHONPATH=str(TESTS),
        GH_HOST="evil.example",
        GH_REPO="evil/r",
        FAKE_CALLS=str(calls),
    )
    env.update(overrides)
    return env
