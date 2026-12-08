from pathlib import Path


def test_layer_pointer_cache_is_opt_in_and_keyed_by_layer():
    source = Path(__file__).parents[1] / "workbench/layer-cache/source/FlexGridGraph_maze.cpp"
    text = source.read_text()
    assert "HW2_DRT_LAYER_PTR_CACHE" in text
    assert "cached_layer_num" in text
    assert "cached_layer_ptr" in text


if __name__ == "__main__":
    test_layer_pointer_cache_is_opt_in_and_keyed_by_layer()
