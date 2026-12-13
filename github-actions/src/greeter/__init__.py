"""A small package for the sample build to build and test."""


def greet(name: str) -> str:
    name = name.strip() or "world"
    return f"Hello, {name}!"
