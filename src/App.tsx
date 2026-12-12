import { Navigate, Route, Routes } from "react-router-dom";
import { ProtectedRoute } from "./components/ProtectedRoute";
import { AuthProvider } from "./contexts/AuthContext";
import { withWindowContext } from "./lib/navigation";
import { AuthCallbackPage } from "./pages/AuthCallbackPage";
import { CreateShipPage } from "./pages/CreateShipPage";
import { DashboardPage } from "./pages/DashboardPage";
import { LoginPage, RegisterPage } from "./pages/AuthPages";

export default function App() {
  return (
    <AuthProvider>
      <Routes>
        <Route path="/login" element={<LoginPage />} />
        <Route path="/register" element={<RegisterPage />} />
        <Route path="/auth/callback" element={<AuthCallbackPage />} />
        <Route path="/create-ship" element={<ProtectedRoute><CreateShipPage /></ProtectedRoute>} />
        <Route path="/dashboard" element={<ProtectedRoute><DashboardPage /></ProtectedRoute>} />
        <Route path="/" element={<Navigate to={withWindowContext("/dashboard")} replace />} />
        <Route path="*" element={<Navigate to={withWindowContext("/login")} replace />} />
      </Routes>
    </AuthProvider>
  );
}
