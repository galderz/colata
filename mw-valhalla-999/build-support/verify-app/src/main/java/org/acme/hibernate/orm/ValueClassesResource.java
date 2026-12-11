package org.acme.hibernate.orm;

import jakarta.ws.rs.GET;
import jakarta.ws.rs.Path;
import jakarta.ws.rs.Produces;
import jakarta.ws.rs.QueryParam;
import jakarta.ws.rs.core.MediaType;

// build.sh verify: GET /value-classes?names=a.B,c.D answers one line per class, "<name>=true|false|missing"
@Path("/value-classes")
public class ValueClassesResource {

    @GET
    @Produces(MediaType.TEXT_PLAIN)
    public String check(@QueryParam("names") String names) {
        StringBuilder out = new StringBuilder();
        if (names == null) {
            return "";
        }
        ClassLoader loader = Thread.currentThread().getContextClassLoader();
        for (String name : names.split(",")) {
            name = name.trim();
            if (name.isEmpty()) {
                continue;
            }
            out.append(name).append('=');
            try {
                out.append(ValueClasses.isValueClass(Class.forName(name, false, loader)));
            } catch (ClassNotFoundException e) {
                out.append("missing");
            }
            out.append('\n');
        }
        return out.toString();
    }
}
