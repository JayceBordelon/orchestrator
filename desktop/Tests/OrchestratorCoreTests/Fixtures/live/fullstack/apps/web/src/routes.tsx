import type { RouteObject } from "react-router";
import Root from "./routes/root.tsx";
import Board from "./routes/board.tsx";
import TaskSheet from "./routes/task.tsx";
import Standup from "./routes/standup.tsx";
export const routes: RouteObject[] = [
  {
    id: "root",
    path: "/",
    Component: Root,
    children: [
      { id: "board", Component: Board, children: [{ index: true, Component: null }, { path: "tasks/:id", Component: TaskSheet }] },
      { path: "standup", Component: Standup },
    ],
  },
];
