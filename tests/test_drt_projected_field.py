"""Check the two projected fields against an independent fine-graph oracle."""
import heapq
from pathlib import Path
import sys
import unittest
import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'scripts'))
from probe_drt_projected_field import ABSENT, INF, layer_bound, projected


class TestProjected(unittest.TestCase):
    def check_graph(self, goals, edges):
        moves = ((0,0,1),(0,0,-1),(0,1,0),(0,-1,0),(1,0,0),(-1,0,0))
        reverse = {u: [] for u in np.ndindex(goals.shape)}
        for u in reverse:
            for d, move in enumerate(moves):
                v = tuple(a+b for a,b in zip(u,move))
                if v in reverse and edges[u+(d,)] != ABSENT:
                    reverse[v].append((u,int(edges[u+(d,)])))
        exact = {u: INF for u in reverse}
        queue = []
        for u in exact:
            if goals[u]:
                exact[u] = 0
                heapq.heappush(queue,(0,u))
        while queue:
            dist,u = heapq.heappop(queue)
            if dist != exact[u]:
                continue
            for v,w in reverse[u]:
                if dist+w < exact[v]:
                    exact[v] = dist+w
                    heapq.heappush(queue,(dist+w,v))
        fields, _, _ = projected(goals,edges)
        bound = np.stack([layer_bound(fields,z) for z in range(goals.shape[0])])
        for u in reverse:
            self.assertLessEqual(int(bound[u]),exact[u])
            for v,w in reverse[u]:
                self.assertLessEqual(int(bound[v]),w+int(bound[u]))
        return bound

    def test_directed(self):
        for seed in range(25):
            rng=np.random.default_rng(seed)
            shape=(4,5,7)
            edges=rng.choice([ABSENT,ABSENT,ABSENT,0,1,23,233],size=shape+(6,)).astype('u4')
            edges[:,:,-1,0]=edges[:,:,0,1]=ABSENT
            edges[:,-1,:,2]=edges[:,0,:,3]=ABSENT
            edges[-1,:,:,4]=edges[0,:,:,5]=ABSENT
            goals=rng.random(shape)<0.035
            goals[-1,-1,-1]=True
            self.check_graph(goals,edges)

    def test_layer_change_required(self):
        edges=np.full((2,2,2,6),ABSENT,dtype='u4')
        edges[0,0,0,0]=4
        edges[0,0,1,4]=7
        edges[1,0,1,2]=3
        goals=np.zeros(edges.shape[:3],dtype=bool)
        goals[1,1,1]=True
        b=self.check_graph(goals,edges)
        self.assertEqual(int(b[0,0,0]),14)
        self.assertEqual(int(b[0,1,0]),INF)


if __name__=='__main__':
    unittest.main()
