from greeter import greet


def test_greet():
    assert greet("ERH Labs") == "Hello, ERH Labs!"


def test_greet_blank():
    assert greet("  ") == "Hello, world!"
