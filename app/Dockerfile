FROM prefecthq/prefect:3.9.5-python3.12

# One image, two roles: `server` (UI + API) and `worker` (runs the ETL flows). See entrypoint.sh.
WORKDIR /opt/flows
COPY flows/ .
COPY entrypoint.sh /opt/entrypoint.sh
# Non-root user that ships with the base image. The server writes its UI build at startup,
# and site-packages isn't writable for this user, so point it at $HOME.
USER prefect
ENV PREFECT_UI_STATIC_DIRECTORY=/home/prefect/ui

ENTRYPOINT ["sh", "/opt/entrypoint.sh"]
CMD ["worker"]
